#!/usr/bin/env python3
"""Convert the supplied A340-600 and its unbranded paint to meter-scale USDZs."""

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


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()

    filename = "A340_lufthansa.glb"
    runtime = "OpenSource-A340-lufthansa.usdz"
    white_runtime = "OpenSource-A340-white.usdz"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source nose points along +X. Rotate it to -Z while keeping +Y up.
    rotation = np.array([[0, 0, 1], [0, 1, 0], [-1, 0, 0]])
    pivot, scale = align(meshes, (0.10, 0.22), 75.27, rotation)
    meshes = merge_material_parts(meshes)
    simplify(meshes, args.meshoptimizer, preserve_livery=False, reduction=3)

    # The blended material uses an opaque RGB atlas. Enable depth writes.
    source.doc["materials"][3]["alphaMode"] = "OPAQUE"
    textures = compress_paint(source)
    with tempfile.TemporaryDirectory(prefix="aerotrack-a340-") as folder:
        package = Path(folder) / runtime
        write_package(source, meshes, package, texture_overrides=textures)
        shutil.copyfile(package, RUNTIME / runtime)

        # The wing atlas also includes blank fuselage and fin islands laid
        # out identically to those on the Lufthansa atlas. Reuse that paint.
        white_package = Path(folder) / "white" / white_runtime
        source.doc["materials"][1]["pbrMetallicRoughness"]["baseColorTexture"]["index"] = 0
        write_package(source, meshes, white_package, texture_overrides=textures)
        shutil.copyfile(white_package, RUNTIME / white_runtime)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    record = dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=runtime,
                  whiteRuntime=white_runtime,
                  sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                  meshes=len(meshes), maxTextureSize=TEXTURE_SIZE, sourceWorldPivot=pivot.tolist(),
                  metersPerSourceUnit=scale, bounds=[points.min(0).tolist(), points.max(0).tolist()])
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{runtime} and {white_runtime}: {source_triangles:,} → {record["triangles"]:,} triangles each')


if __name__ == "__main__":
    main()
