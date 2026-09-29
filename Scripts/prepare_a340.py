#!/usr/bin/env python3
"""Prepare a shared A340-600 airframe and Lufthansa paint for AeroTrack."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/OpenSource/A340"
AIRFRAME = "A340.usdz"
LUFTHANSA_PAINT = Path("Liveries/A340-lufthansa")
TEXTURE_SIZE = 2048


def compress_paint(source):
    """Downsample the opaque color atlases and encode them without chroma subsampling."""
    textures = {}
    for index, image in enumerate(source.doc["images"]):
        view = source.doc["bufferViews"][image["bufferView"]]
        start = view.get("byteOffset", 0)
        textures[index] = subprocess.run(
            ["magick", "png:-", "-resize", f"{TEXTURE_SIZE}x{TEXTURE_SIZE}>",
             "-strip", "-sampling-factor", "4:4:4", "-quality", "93", "jpg:-"],
            input=source.binary[start:start + view["byteLength"]],
            stdout=subprocess.PIPE, check=True,
        ).stdout
        image["mimeType"] = "image/jpeg"
    return textures


def convert(meshoptimizer):
    filename = "A340_lufthansa.glb"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source nose points along +X. Rotate it to -Z while keeping +Y up.
    rotation = np.array([[0, 0, 1], [0, 1, 0], [-1, 0, 0]])
    pivot, scale = align(meshes, (0.10, 0.22), 75.27, rotation)
    meshes = merge_material_parts(meshes)
    simplify(meshes, meshoptimizer, preserve_livery=False, reduction=3)

    # The blended material uses an opaque RGB atlas. Enable depth writes.
    source.doc["materials"][3]["alphaMode"] = "OPAQUE"
    textures = compress_paint(source)
    paint_slot = source.doc["materials"][1]["pbrMetallicRoughness"]["baseColorTexture"]
    branded_image = source.doc["textures"][paint_slot["index"]]["source"]
    # The wing atlas also contains blank fuselage and fin islands at the same UVs.
    paint_slot["index"] = 0
    with tempfile.TemporaryDirectory(prefix="aerotrack-a340-") as folder:
        folder = Path(folder)
        package = folder / AIRFRAME
        write_package(source, meshes, package, texture_overrides=textures)
        livery = folder / LUFTHANSA_PAINT
        livery.mkdir(parents=True)
        (livery / "basecolor.jpg").write_bytes(textures[branded_image])
        recipe = {"M1": {"baseColor": "basecolor.jpg"}}
        (livery / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
        shutil.copyfile(package, RUNTIME / AIRFRAME)
        shutil.copytree(livery, RUNTIME / LUFTHANSA_PAINT, dirs_exist_ok=True)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                materialOverrides=dict(lufthansa=str(LUFTHANSA_PAINT / "materials.json")),
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), maxTextureSize=TEXTURE_SIZE, sourceWorldPivot=pivot.tolist(),
                metersPerSourceUnit=scale, bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()
    record = convert(args.meshoptimizer)
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
