#!/usr/bin/env python3
"""Prepare the shared 747-8 Intercontinental airframe and Lufthansa paint."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package, write_texture
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/OpenSource/B747"
AIRFRAME = "B747-8.usdz"
LUFTHANSA_PAINT = Path("Liveries/B747-8-lufthansa")
LENGTH_METERS = 76.30


def white_atlas(source, path):
    """Retouch the 2K exterior atlas while keeping its original UV layout."""
    view = source.doc["bufferViews"][source.doc["images"][0]["bufferView"]]
    start = view.get("byteOffset", 0)
    raw = subprocess.run(
        ["magick", "jpeg:-", "-depth", "8", "rgb:-"],
        input=source.binary[start:start + view["byteLength"]], stdout=subprocess.PIPE, check=True,
    ).stdout
    base = np.frombuffer(raw, dtype=np.uint8).reshape(2048, 2048, 3)
    paint = base.copy()

    # Rectangle coordinates use the 1024-pixel inspection image. Copy
    # clean paint from the same rows to retain the fuselage's shading.
    for left, top, right, bottom, donor in (
        (196, 782, 371, 810, 458), (196, 918, 371, 947, 458),  # Titles
        (198, 759, 245, 770, 248), (198, 958, 245, 970, 248),  # Aircraft names
        (107, 783, 132, 808, 147), (107, 920, 132, 946, 147),  # Nose cranes
        (131, 817, 149, 834, 156), (131, 894, 149, 912, 156),  # Alliance logos
        (268, 490, 375, 505, 205), (268, 633, 375, 648, 205),  # Website
        (313, 463, 375, 477, 244), (313, 659, 375, 673, 244),  # Registration and flag
        (857, 874, 883, 892, 849),  # Gear door registration
    ):
        rows = slice(top * 2, bottom * 2)
        clean = np.median(base[rows, donor * 2:donor * 2 + 8], axis=1)
        paint[rows, left * 2:right * 2] = clean[:, None]

    # The left and right fin islands occupy opposite corners. Repaint
    # the navy panels and crane circles and retain the leading-edge metal.
    for left, right, logo_x, id_x in ((31, 354, 132, 82), (670, 993, 892, 942)):
        rows = slice(0, 194 * 2)
        columns = slice(left * 2, right * 2)
        section = base[rows, columns].astype(float)
        y, x = np.ogrid[:194 * 2, left * 2:right * 2]
        navy = (section[:, :, 0] < 75) & (section[:, :, 2] - section[:, :, 0] > 20)
        logo = (x - logo_x * 2) ** 2 + (y - 95 * 2) ** 2 < (46 * 2) ** 2
        registration = (abs(x - id_x * 2) < 9 * 2) & (abs(y - 170 * 2) < 8 * 2)
        white = np.broadcast_to(np.rint(248 - 0.045 * y), navy.shape)
        mask = navy | logo | registration
        paint[rows, columns][mask] = white[mask, None]

    subprocess.run(
        ["magick", "-size", "2048x2048", "-depth", "8", "rgb:-",
         "-sampling-factor", "4:4:4", "-quality", "94", str(path)],
        input=paint.tobytes(), check=True,
    )
    return path.read_bytes()


def convert():
    filename = "boeing_747_830i_lufthansa.glb"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source has +Y up and its nose points along +Z.
    pivot, scale = align(meshes, (0.31, 0.41), LENGTH_METERS, np.diag([-1, 1, -1]))
    meshes = merge_material_parts(meshes)

    # The second atlas is used by recessed bays and interior parts. Its
    # texture contains their detail, so use map lighting for those surfaces.
    interior = source.doc["materials"][1]
    interior.pop("emissiveFactor", None)
    interior["pbrMetallicRoughness"].update(metallicFactor=0, roughnessFactor=0.55)

    with tempfile.TemporaryDirectory(prefix="aerotrack-b747-") as temporary:
        folder = Path(temporary)
        package = folder / AIRFRAME
        write_package(source, meshes, package,
                      texture_overrides={0: white_atlas(source, folder / "white-exterior.jpg")})
        livery = folder / LUFTHANSA_PAINT
        livery.mkdir(parents=True)
        write_texture(source, 0, livery / "basecolor.jpg")
        recipe = {"M0": {"baseColor": "basecolor.jpg"}}
        (livery / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(livery, RUNTIME / LUFTHANSA_PAINT, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                materialOverrides=dict(lufthansa=str(LUFTHANSA_PAINT / "materials.json")),
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    record = convert()
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
