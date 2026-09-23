#!/usr/bin/env python3
"""Prepare the supplied Lufthansa A350-900 for AeroTrack."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from paint_a320 import png
from prepare_a319 import read_png
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/OpenSource/A350"
FAN_MATERIAL = 15
TAIL_DECAL_MATERIAL = 26


def restore_materials(source, folder):
    """Restore the exported glass and bind the tail crane to the source logo alpha."""
    doc = source.doc
    for material in doc["materials"]:
        material.setdefault("pbrMetallicRoughness", {})
    for index in (1, 3):  # Cabin panes and cockpit glass
        doc["materials"][index]["pbrMetallicRoughness"].update(
            baseColorFactor=[0.045, 0.065, 0.085, 1], metallicFactor=0, roughnessFactor=0.28)

    # The tail decal plane already maps to the crane at the start of the
    # wordmark atlas. Reuse its alpha with white ink for the navy tail.
    view = doc["bufferViews"][doc["images"][0]["bufferView"]]
    start = view.get("byteOffset", 0)
    decal = read_png(bytes(source.binary[start:start + view["byteLength"]]), 4).copy()
    decal[:, :, :3] = 255
    path = folder / "tail-crane.png"
    png(path, decal)
    index = len(doc["images"])
    doc["images"].append({"mimeType": "image/png"})
    doc["textures"].append({"source": index, "sampler": 0})
    tail = doc["materials"][TAIL_DECAL_MATERIAL]
    tail["alphaMode"] = "BLEND"
    tail["pbrMetallicRoughness"]["baseColorTexture"] = {"index": len(doc["textures"]) - 1}
    return {index: path.read_bytes()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()

    filename = "a350-900_lufthansa.glb"
    runtime = "OpenSource-A350-900-lufthansa.usdz"
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source already points along -Z with +Y up.
    pivot, scale = align(meshes, (0.17, 0.32), 66.80, np.eye(3))
    for mesh in meshes:
        material = source.doc["materials"][mesh["material"]]
        if mesh["material"] == TAIL_DECAL_MATERIAL:
            # The exported decal uses the same left-facing UVs on both sides.
            # Flip U on the +X side so both cranes point toward the nose.
            right = mesh["p"][:, 0] > 0
            mesh["uv"][right, 0] = mesh["uv"][:, 0].max() - mesh["uv"][right, 0]
        elif "baseColorTexture" not in material.get("pbrMetallicRoughness", {}):
            mesh["uv"] = None
    meshes = merge_material_parts(meshes)
    # The two detailed fans account for most of the source polygons. Keep
    # the shell and layered cabin detail intact to avoid coplanar artifacts.
    fans = [mesh for mesh in meshes if mesh["material"] == FAN_MATERIAL]
    simplify(fans, args.meshoptimizer, preserve_livery=False, reduction=12)

    with tempfile.TemporaryDirectory(prefix="aerotrack-a350-900-") as folder:
        package = Path(folder) / runtime
        overrides = restore_materials(source, Path(folder))
        write_package(source, meshes, package, texture_overrides=overrides)
        shutil.copyfile(package, RUNTIME / runtime)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    record = dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=runtime,
                  sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                  meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                  bounds=[points.min(0).tolist(), points.max(0).tolist()])
    (SOURCE / "manifest-a350-900.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{runtime}: {source_triangles:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
