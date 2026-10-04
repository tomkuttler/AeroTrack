#!/usr/bin/env python3
"""Bake the reference Lufthansa scheme into the A321neo's existing UVs."""

import json
from pathlib import Path
import subprocess
import tempfile

import numpy as np

from paint_a320 import png, read_png
from paint_a32x_white import read_atlas
from prepare_a319 import NAVY, SOURCE as A319_SOURCE, sample, uv_triangle_samples
from prepare_a321neo import FILENAME, SOURCE, aligned_meshes, separate_dorsal_antenna, white_atlases
from prepare_a380 import GLB, RUNTIME


OUTPUT = RUNTIME / "Liveries/A321neo/lufthansa"
ARTWORK = A319_SOURCE / "artwork"
ATLASES = {0: 0, 1: 2, 5: 5, 14: 7, 16: 12, 18: 16, 20: None}
NOSE_ATLASES = (5, 7)
REAR_ATLASES = (0, 2, 12)


def lettering(label):
    # Rasterize small profile lettering at ample resolution before UV sampling.
    data = subprocess.run(
        ["magick", "-background", "none", "-fill", "white", "-font",
         "/System/Library/Fonts/HelveticaNeue.ttc", "-pointsize", "100",
         f"label:{label}", "-trim", "+repage", "PNG32:-"],
        stdout=subprocess.PIPE, check=True,
    ).stdout
    return read_png(data, 4)[:, :, 3]


def alliance_mark():
    lufthansa = GLB(SOURCE / "A321_lufthansa.glb")
    # Reuse the small badge from the existing Lufthansa A321 nose atlas.
    badge = read_atlas(lufthansa, 7)[555:592, 310:342, :3][::-1]
    return np.rint(np.clip((234 - badge.mean(axis=2)) * 1.3, 0, 255)).astype(np.uint8)


def project(mask, x, y, z, left, right, bottom, top, *, face_nose=False):
    u = (z - left) / (right - left)
    if not face_nose:
        u = np.where(x < 0, u, 1 - u)
    return sample(mask, u, (top - y) / (top - bottom))


def blend(color, alpha, paint):
    color += (paint - color) * alpha


def paint_flags(color, y, z, side):
    top, bottom = 0.17, -0.13
    flag = side & (y >= bottom) & (y <= top)
    german = flag & (z >= 10.80) & (z <= 11.30)
    for edge, stripe in ((0.07, (22, 22, 25)), (-0.03, (202, 35, 42)), (bottom, (252, 199, 35))):
        rows = german & (y >= edge)
        color[rows] = stripe
        german &= ~rows

    eu = flag & (z >= 11.43) & (z <= 11.91)
    color[eu] = (29, 47, 113)
    for angle in np.arange(12) * np.pi / 6:
        star = (z - 11.67 - 0.092 * np.cos(angle)) ** 2 + (y - 0.02 - 0.092 * np.sin(angle)) ** 2
        color[eu & (star < 0.013 ** 2)] = (252, 210, 47)


def profile_paint(index, positions, base, artwork):
    x, y, z = positions.T
    color = base.astype(float)
    if index in REAR_ATLASES:
        forward_edge = 13.05 + 0.73 * y
        aft_edge = 19.68 + 0.29 * y
        band = np.minimum(z - forward_edge, aft_edge - z)
        paint = np.clip(band * 65 + 0.5, 0, 1)[:, None]
        shade = np.clip(color[:, :3].mean(axis=1, keepdims=True) / 244, 0, 1.08)
        blend(color[:, :3], paint, NAVY * shade)
        if index in (0, 12):
            side = np.abs(x) > 1.65
            registration = project(artwork["registration"], x, y, z, 9.22, 10.63, -0.13, 0.17)
            blend(color[:, :3], registration * side[:, None], NAVY)
            paint_flags(color[:, :3], y, z, side)
    elif index in NOSE_ATLASES:
        side = (np.abs(x) > 0.75)[:, None]
        for name, left, right, bottom, top in (
            ("wordmark", -16.18, -9.95, 1.03, 2.05),
            ("type", -16.18, -14.27, -0.06, 0.13),
            ("name", -16.18, -15.10, -0.27, -0.09),
            ("crane", -19.51, -18.93, -0.56, 0.02),
            ("alliance", -18.59, -18.13, 0.43, 0.97),
        ):
            alpha = project(artwork[name], x, y, z, left, right, bottom, top, face_nose=name == "crane")
            blend(color[:, :3], alpha * side, NAVY)
    elif index == 16:
        # The fin and dorsal fairing share their atlas with the wheels and stabilizers.
        fin = (np.abs(x) < 1.4) & (z > 13.1) & (y > 1.05)
        color[fin, :3] = NAVY
        logo = project(artwork["crane"], x, y, z, 17.05, 20.01, 2.79, 5.75, face_nose=True)
        blend(color[:, :3], logo * fin[:, None], 248)
    else:
        winglet = np.abs(x) > 17.3
        logo = project(artwork["crane"], x, y, z, 4.62, 5.04, 1.26, 1.68, face_nose=True)
        blend(color[:, :3], logo * winglet[:, None], NAVY)
    return np.rint(color).astype(np.uint8)


def bake(index, base, meshes, artwork):
    height, width = base.shape[:2]
    painted = base.copy()
    covered = np.zeros((height, width), dtype=bool)
    changed = np.zeros_like(covered)
    for mesh in meshes:
        for rows, columns, positions in uv_triangle_samples(mesh, width, height):
            original = base[rows, columns]
            color = profile_paint(index, positions, original, artwork)
            modified = np.any(color != original, axis=1)
            painted[rows[modified], columns[modified]] = color[modified]
            changed[rows[modified], columns[modified]] = True
            covered[rows, columns] = True

    # Extend edited UV islands into their gutters for bilinear filtering.
    for _ in range(5):
        previous = changed.copy()
        for axis, shift in ((0, 1), (0, -1), (1, 1), (1, -1)):
            fill = np.roll(previous, shift, axis=axis) & ~covered
            if axis == 0:
                fill[0 if shift == 1 else -1, :] = False
            else:
                fill[:, 0 if shift == 1 else -1] = False
            painted[fill] = np.roll(painted, shift, axis=axis)[fill]
            covered[fill] = True
            changed[fill] = True
    return painted


def main():
    source = GLB(SOURCE / FILENAME)
    meshes, _, _, _ = aligned_meshes(source)
    meshes = separate_dorsal_antenna(source, meshes)
    artwork = {name: read_png((ARTWORK / f"{name}.png").read_bytes(), 4)[:, :, 3]
               for name in ("wordmark", "crane")}
    artwork.update(registration=lettering("D-AIEF"), type=lettering("Airbus A321neo"),
                   name=lettering("Forchheim"), alliance=alliance_mark())
    with tempfile.TemporaryDirectory(prefix="aerotrack-a321neo-lufthansa-") as folder:
        atlases = white_atlases(source, Path(folder))
        OUTPUT.mkdir(parents=True, exist_ok=True)
        recipe = {}
        for material, index in ATLASES.items():
            if index is None:
                # Match the solid winglet material's linear gray in sRGB.
                base = np.full((1024, 1024, 4), (206, 206, 206, 255), dtype=np.uint8)
                filename = "winglet.png"
            else:
                base = read_png(atlases[index], 4) if index in atlases else read_atlas(source, index)
                filename = f"texture-{index}.png"
            parts = [mesh for mesh in meshes if mesh["material"] == material]
            png(OUTPUT / filename, bake(index, base, parts, artwork))
            recipe[f"M{material}"] = {"baseColor": filename}
        (OUTPUT / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")


if __name__ == "__main__":
    main()
