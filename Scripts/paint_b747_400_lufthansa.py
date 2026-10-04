#!/usr/bin/env python3
"""Bake the Lufthansa passenger 747-400 scheme into the white airframe's UVs."""

import json
from pathlib import Path
from zipfile import ZipFile

import numpy as np

from paint_a320 import read_png
from paint_a321neo_lufthansa import ARTWORK, alliance_mark, bake, blend, lettering, project
from prepare_a319 import NAVY
from prepare_a380 import GLB, RUNTIME
from prepare_b747_400 import (
    AIRFRAME, FILENAME, SOURCE, aligned_exterior, encode_jpeg, jpeg_pixels,
)


OUTPUT = RUNTIME / "Liveries/B747-400/lufthansa"
FORWARD_IMAGES = {8, 16, 18, 21, 55, 57}
AFT_IMAGES = {8, 17, 21, 22, 67, 68, 69, 71}
FIN_IMAGES = {26, 30}
FORWARD_MARKINGS = (
    ("wordmark", -24.82, -15.43, 0.67, 2.12),
    ("type", -24.83, -22.84, -0.83, -0.53),
    ("crane", -29.85, -28.93, 0.90, 1.82),
    ("alliance", -27.47, -26.92, 2.55, 3.18),
)


def profile_paint(index, positions, base, artwork):
    x, y, z = positions.T
    color = base.astype(float)
    if index in FORWARD_IMAGES:
        side = (np.abs(x) > 1.65)[:, None]
        for name, left, right, bottom, top in FORWARD_MARKINGS:
            alpha = project(artwork[name], x, y, z, left, right, bottom, top, face_nose=name == "crane")
            blend(color, alpha * side, NAVY)

    if index in AFT_IMAGES:
        # A diagonal band follows the fin's sweep and continues across the
        # rear fuselage, including the door and the belly.
        forward_edge = 16.75 + 1.09 * y
        aft_edge = 29.35 + 0.71 * y
        distance = np.minimum(z - forward_edge, aft_edge - z)
        shade = np.clip(color.mean(axis=1, keepdims=True) / 244, 0, 1.08)
        blend(color, np.clip(distance * 45 + 0.5, 0, 1)[:, None], NAVY * shade)

    if index in FIN_IMAGES:
        crane = project(artwork["crane"], x, y, z, 26.62, 31.61, 4.04, 9.03, face_nose=True)
        blend(color, crane, 248)
    elif index in (67, 68):
        flag = (np.abs(x) > 2.6) & (z >= 12.55) & (z <= 13.15)
        flag &= (y >= -1.59) & (y <= -1.17)
        color[flag] = (252, 199, 35)
        color[flag & (y > -1.45)] = (202, 35, 42)
        color[flag & (y > -1.31)] = (22, 22, 25)

    return np.rint(color).astype(np.uint8)


def main():
    source = GLB(SOURCE / FILENAME)
    meshes, _, _ = aligned_exterior(source.meshes())
    artwork = {name: read_png((ARTWORK / f"{name}.png").read_bytes(), 4)[:, :, 3]
               for name in ("wordmark", "crane")}
    artwork.update(type=lettering("Boeing 747-400"), alliance=alliance_mark())

    parts_by_image = {}
    for mesh in meshes:
        material = source.doc["materials"][mesh["material"]]["pbrMetallicRoughness"]
        if texture := material.get("baseColorTexture"):
            index = source.doc["textures"][texture["index"]]["source"]
            if index in FORWARD_IMAGES | AFT_IMAGES | FIN_IMAGES:
                parts_by_image.setdefault(index, []).append(mesh)

    OUTPUT.mkdir(parents=True, exist_ok=True)
    recipe = {}
    with ZipFile(RUNTIME / AIRFRAME) as airframe:
        images = {Path(name).name: name for name in airframe.namelist()}
        for index, parts in sorted(parts_by_image.items()):
            filename = f"texture-{index}.jpg"
            base = jpeg_pixels(airframe.read(images[filename]), 1024)
            if index in FIN_IMAGES:
                # All islands in these atlases belong to the fin. Carry navy
                # through the gutters and across the fin's repeating UV seam.
                shade = np.clip(base.mean(axis=2, keepdims=True) / 244, 0.85, 1.08)
                base = np.rint(NAVY * shade).astype(np.uint8)
            painted = bake(index, base, parts, artwork, paint=profile_paint,
                           gutter=24 if index in (67, 68, 69, 71) else 5)
            if not np.array_equal(painted, base):
                (OUTPUT / filename).write_bytes(encode_jpeg(painted))
                for part in parts:
                    recipe[f'M{part["material"]}'] = {"baseColor": filename}
    (OUTPUT / "materials.json").write_text(json.dumps(recipe, indent=2, sort_keys=True) + "\n")


if __name__ == "__main__":
    main()
