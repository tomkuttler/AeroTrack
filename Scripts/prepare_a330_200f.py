#!/usr/bin/env python3
"""Derive the white A330-200F from AeroTrack's bundled A330-200."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png, rounded_rect
from paint_a321neo_lufthansa import bake
from prepare_a330_200 import LENGTH, SPAN
from prepare_a380 import RUNTIME
from prepare_b777_200er import replace_geometry
from prepare_b777f import clear_strip
from prepare_profile_paint_uvs import meshes


SOURCE = RUNTIME / "A330-200.usdz"
AIRFRAME = "A330-200F.usdz"

# The A330 paint atlas has a forward and aft island for each side.
# Bounds in an 800-pixel view of the white atlas.
WINDOW_STRIPS = (
    (373, 27, 800, 49), (373, 171, 800, 194),
    (0, 605, 304, 629), (0, 749, 304, 773),
)
EXIT_DOORS = (
    (537, 15, 577, 62), (537, 157, 577, 206),
    (59, 596, 86, 641), (305, 590, 341, 636),
    (59, 737, 86, 780), (305, 743, 341, 787),
)

CARGO_DOOR_STATION = 9.92
CARGO_DOOR_CENTER = 0.97
CARGO_DOOR_WIDTH = 3.69
CARGO_DOOR_HEIGHT = 2.56
BULK_DOOR_STATION = 42.6

# Approximate the molded fairing around the retracted nose gear. Its profile
# has a short forward transition and a longer taper into the belly aft.
FAIRING_START = 3.4
FAIRING_END = 11.6
FAIRING_HALF_WIDTH = 1.35
FAIRING_DEPTH = 0.56


def ease(position, start, end):
    t = np.clip((position - start) / (end - start), 0, 1)
    return t * t * (3 - 2 * t), 6 * t * (1 - t) / (end - start)


def subdivide(triangles):
    a, b, c = np.moveaxis(triangles, 1, 0)
    ab, bc, ca = (a + b) / 2, (b + c) / 2, (c + a) / 2
    return np.concatenate([np.stack(vertices, axis=1) for vertices in (
        (a, ab, ca), (ab, b, bc), (ca, bc, c), (ab, bc, ca),
    )])


def reshape(mesh):
    triangles = np.column_stack((mesh["p"], mesh["n"], mesh["uv"]))[mesh["f"]]
    points = triangles[..., :3]
    low, high = points.min(1), points.max(1)
    fairing = ((low[:, 0] < FAIRING_HALF_WIDTH) & (high[:, 0] > -FAIRING_HALF_WIDTH)
               & (low[:, 1] < -1.45)
               & (low[:, 2] < FAIRING_END - LENGTH / 2)
               & (high[:, 2] > FAIRING_START - LENGTH / 2))
    nose = triangles[fairing]
    # Refine only the underside. Interpolating the original surface and UVs
    # keeps the cockpit, front doors and surrounding skin in place.
    for _ in range(3):
        nose = subdivide(nose)
    p, n = nose[..., :3], nose[..., 3:6]
    x, y, z = np.moveaxis(p, -1, 0)
    forward, forward_slope = ease(z + LENGTH / 2, FAIRING_START, 5.8)
    aft, aft_slope = ease(z + LENGTH / 2, FAIRING_END, 7.7)
    cross, cross_slope = ease(abs(x), FAIRING_HALF_WIDTH, .42)
    belly, belly_slope = ease(y, -1.45, -1.95)
    depth = FAIRING_DEPTH * forward * aft * cross * belly

    # Transform the interpolated normals with the gradient of the deformation.
    new_y = n[..., 1] / (1 - FAIRING_DEPTH * forward * aft * cross * belly_slope)
    n[..., 0] += new_y * FAIRING_DEPTH * forward * aft * belly * cross_slope * np.sign(x)
    n[..., 2] += new_y * FAIRING_DEPTH * cross * belly * (forward_slope * aft + forward * aft_slope)
    n[..., 1] = new_y
    n /= np.linalg.norm(n, axis=2, keepdims=True)
    y -= depth

    vertices, faces = np.unique(
        np.round(np.concatenate((triangles[~fairing], nose)).reshape(-1, 8), 7),
        axis=0, return_inverse=True,
    )
    return dict(p=vertices[:, :3], n=vertices[:, 3:6], uv=vertices[:, 6:], f=faces.reshape(-1, 3))


def cargo_paint(_slot, positions, pixels, _artwork):
    x, y, z = positions.T
    horizontal = z + LENGTH / 2 - CARGO_DOOR_STATION
    vertical = y - CARGO_DOOR_CENTER
    outline = rounded_rect(horizontal, vertical, CARGO_DOOR_WIDTH, CARGO_DOOR_HEIGHT, .14)
    seam = np.clip((.083 - abs(outline)) / .061, 0, 1)
    # Three small recessed catches along the bottom of the main-deck door.
    for center in (-1.35, 0, 1.35):
        catch = rounded_rect(horizontal - center, vertical + 1.12, .17, .086, .022)
        seam = np.maximum(seam, .68 * np.clip(.5 - catch / .050, 0, 1))
    bulk = rounded_rect(z + LENGTH / 2 - BULK_DOOR_STATION, y + 1.10, .95, .75, .075)
    bulk_seam = np.clip((.086 - abs(bulk)) / .065, 0, 1)
    strength = .39 * seam * (x < -1.1) + .32 * bulk_seam * (x > 1.1)
    return np.rint(pixels * (1 - strength[:, None])).astype(np.uint8)


def clear_exit(pixels, bounds):
    height, width = pixels.shape[:2]
    left, top, right, bottom = np.rint(np.array(bounds) * [width, height, width, height] / 800).astype(int)
    row = pixels[top:bottom]
    # Interpolate from either side to keep the fuselage's vertical shading.
    before = np.median(row[:, left - 5:left], axis=1, keepdims=True)
    after = np.median(row[:, right:right + 5], axis=1, keepdims=True)
    position = np.linspace(0, 1, right - left)[None, :, None]
    paint = before + (after - before) * position
    columns = np.arange(right - left)
    rows = np.arange(bottom - top)
    edge = np.minimum(np.minimum(columns, columns[::-1])[None, :], np.minimum(rows, rows[::-1])[:, None])
    strength = np.clip(edge / 5, 0, 1)[..., None]
    strip = row[:, left:right]
    strip[:] = np.rint(strip + (paint - strip) * strength)


def repaint(path, mesh):
    pixels = read_png(path.read_bytes(), 3).copy()
    for bounds in EXIT_DOORS:
        clear_exit(pixels, bounds)
    for bounds in WINDOW_STRIPS:
        clear_strip(pixels, bounds)
    # Keep the donor's crew and lower-deck cargo doors. Bake the two added
    # door outlines onto their respective fuselage islands.
    triangles = mesh["p"][mesh["f"]]
    low, high = triangles.min(1), triangles.max(1)
    port = (low[:, 0] < -1.1) & (low[:, 2] < CARGO_DOOR_STATION + 3 - LENGTH / 2)
    bulk_z = BULK_DOOR_STATION - LENGTH / 2
    bulk = (high[:, 0] > 1.1) & (low[:, 2] < bulk_z + 1) & (high[:, 2] > bulk_z - 1)
    source = dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1], f=mesh["f"][port | bulk])
    png(path, bake(0, pixels, [source], None, paint=cargo_paint))


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-a332f-") as directory:
        folder = Path(directory)
        with zipfile.ZipFile(SOURCE) as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        ascii_path = folder / "aircraft.usda"
        subprocess.run(["usdcat", str(root), "-o", str(ascii_path)], check=True)
        text = ascii_path.read_text()
        [(match, mesh)] = meshes(text)
        model = reshape(mesh)
        repaint(folder / "0/texture-0.png", mesh)
        ascii_path.write_text(text[:match.start()] + replace_geometry(match[0], model) + text[match.end():])

        package = folder / AIRFRAME
        subprocess.run(["usdcat", str(ascii_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", AIRFRAME, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {LENGTH:.2f} m length, {SPAN:.2f} m span, {len(model['f']):,} triangles")


if __name__ == "__main__":
    main()
