#!/usr/bin/env python3
"""Build the white 777 Freighter from the bundled 777-200ER and 777-300ER."""

from pathlib import Path
import shutil
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png, rounded_rect
from paint_a321neo_lufthansa import bake
from paint_swiss import wrap_u
from prepare_a380 import RUNTIME
from prepare_b747_400 import encode_jpeg, jpeg_pixels
from prepare_b777_200er import replace_geometry
from prepare_profile_paint_uvs import meshes


AIRFRAME = "B777F.usdz"
LENGTH = 63.73
SPAN = 64.80
ENGINE_SLOT = 3
WING_SLOT = 4

# Passenger details in the donor's fuselage atlases, in an 800-pixel view.
# The front crew doors, first two windows and cockpit glass lie outside these strips.
PASSENGER_STRIPS = {
    0: ((0, 207, 405, 322), (0, 382, 390, 494), (0, 541, 517, 630), (0, 670, 517, 750)),
    1: ((426, 442, 552, 533), (1, 548, 122, 650)),
    2: ((262, 55, 800, 145), (262, 372, 800, 452)),
}

# Side, distance from nose, height of center above the fuselage centerline,
# width and height. The main-deck door is on the port side.
CARGO_DOORS = (
    (-1, 41.2, 1.08, 3.72, 3.05),
    (1, 11.8, -1.55, 2.69, 1.70),
    (1, 41.7, -1.55, 2.69, 1.70),
    (1, 46.3, -1.55, .91, 1.14),
)


def freighter_wing(base, donor):
    wing = donor[WING_SLOT]
    # The engines retained their shape when the -200ER was derived. Their
    # matching coordinates register the donor wing to the shorter fuselage.
    shift = base[ENGINE_SLOT]["p"][:, 2].min() - donor[ENGINE_SLOT]["p"][:, 2].min()
    wing["p"][:, 2] += shift
    x = wing["p"][:, 0].copy()
    tip = abs(x).max()
    start = 25.0
    t = np.clip((abs(x) - start) / (tip - start), 0, 1)
    span_change = SPAN / 2 - tip
    wing["p"][:, 0] += np.sign(x) * span_change * t**2
    wing["n"][:, 0] /= 1 + 2 * span_change * t / (tip - start)
    wing["n"] /= np.linalg.norm(wing["n"], axis=1, keepdims=True)
    return wing


def clear_strip(pixels, bounds):
    height, width = pixels.shape[:2]
    left, top, right, bottom = np.rint(np.array(bounds) * [width, height, width, height] / 800).astype(int)
    strip = pixels[top:bottom, left:right]
    above = np.median(pixels[top - 4:top, left:right], axis=0)
    below = np.median(pixels[bottom:bottom + 4, left:right], axis=0)
    y = np.linspace(0, 1, len(strip))[:, None, None]
    fill = above * (1 - y) + below * y
    columns = np.arange(left, right)
    # Retain the existing paint at internal strip edges. Some window rows
    # continue all the way to the UV tile edge and need full coverage there.
    strength = np.ones(len(columns))
    if left > 0:
        strength *= np.clip((columns - left) / 8, 0, 1)
    if right < width:
        strength *= np.clip((right - 1 - columns) / 8, 0, 1)
    strip[:] = np.rint(strip + (fill - strip) * strength[None, :, None])


def cargo_paint(_slot, positions, pixels, _artwork):
    x, y, z = positions.T
    paint = pixels.astype(float)
    for side, station, center_y, width, height in CARGO_DOORS:
        distance = rounded_rect(z - (station - LENGTH / 2), y - center_y, width, height, .08)
        seam = np.clip((.078 - abs(distance)) / .054, 0, 1) * (side * x > 1.8)
        paint *= 1 - .40 * seam[:, None]
    return np.rint(paint).astype(np.uint8)


def cargo_faces(mesh):
    triangles = mesh["p"][mesh["f"]]
    low, high = triangles.min(1), triangles.max(1)
    selected = np.zeros(len(triangles), dtype=bool)
    for side, station, y, width, height in CARGO_DOORS:
        z = station - LENGTH / 2
        lateral = -low[:, 0] if side < 0 else high[:, 0]
        selected |= ((lateral > 1.8) & (high[:, 2] > z - width / 2 - .1)
                     & (low[:, 2] < z + width / 2 + .1)
                     & (high[:, 1] > y - height / 2 - .1) & (low[:, 1] < y + height / 2 + .1))
    return wrap_u(dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1], f=mesh["f"][selected]))


def repaint(folder, base):
    for slot, strips in PASSENGER_STRIPS.items():
        albedo = folder / f"texture-{3 * slot}.jpg"
        pixels = jpeg_pixels(albedo.read_bytes(), 2048)
        for bounds in strips:
            clear_strip(pixels, bounds)
        painted = bake(slot, pixels, [cargo_faces(base[slot])], None, paint=cargo_paint)
        albedo.write_bytes(encode_jpeg(painted))
        for index in (3 * slot + 1, 3 * slot + 2):
            path = folder / f"texture-{index}.png"
            pixels = read_png(path.read_bytes(), 3).copy()
            for bounds in strips:
                clear_strip(pixels, bounds)
            png(path, pixels)


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-b777f-") as temporary:
        folder = Path(temporary)
        with zipfile.ZipFile(RUNTIME / "B777-200ER.usdz") as archive:
            archive.extractall(folder)
            root = folder / archive.namelist()[0]
        donor_path, base_path = folder / "donor.usda", folder / "aircraft.usda"
        subprocess.run(["usdcat", str(RUNTIME / "B777-300ER.usdz"), "-o", str(donor_path)], check=True)
        subprocess.run(["usdcat", str(root), "-o", str(base_path)], check=True)
        text = base_path.read_text()
        parts = list(meshes(text))
        base = {mesh["material"]: mesh for _, mesh in parts}
        donor = {mesh["material"]: mesh for _, mesh in meshes(donor_path.read_text())}
        wing_match = next(match for match, mesh in parts if mesh["material"] == WING_SLOT)
        wing = freighter_wing(base, donor)
        base_path.write_text(text[:wing_match.start()] + replace_geometry(wing_match[0], wing) + text[wing_match.end():])
        repaint(folder / "0", base)

        package = folder / AIRFRAME
        subprocess.run(["usdcat", str(base_path), "-o", str(root)], check=True)
        subprocess.run(["usdzip", AIRFRAME, "--asset", root.name], cwd=folder, check=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    print(f"{AIRFRAME}: {LENGTH:.2f} m length, {SPAN:.2f} m span")


if __name__ == "__main__":
    main()
