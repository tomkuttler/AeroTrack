#!/usr/bin/env python3
"""Build the bundled Boeing 737 MAX 8 from the supplied GLB."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify
from prepare_profile_paint_uvs import B737_AIRFRAME, prepare


SOURCE = ROOT / "AssetSources/Models/B737/boeing_737_max_8.glb"
AIRFRAME = f"{B737_AIRFRAME}.usdz"
LENGTH_METERS = 39.50
# Three loose parts sit more than 35 m from the centerline.
DETACHED_PARTS = {"Object_251", "Object_253", "Object_255"}
PAINT_MATERIALS = {12, 19, 20, 26}  # Fuselage, fin, wings and horizontal stabilizers


def convert(meshoptimizer):
    source = GLB(SOURCE)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    aircraft = [mesh for mesh in meshes if mesh["name"] not in DETACHED_PARTS]

    # The flattened source has its nose along -X and up along +Y.
    rotation = np.array([[0, 0, -1], [0, 1, 0], [1, 0, 0]])
    pivot, scale = align(aircraft, (0.26, 0.32), LENGTH_METERS, rotation)
    # Keep the airframe's paint UVs and simplify the untextured detail
    # meshes across their UV seams.
    for mesh in aircraft:
        if mesh["material"] not in PAINT_MATERIALS:
            mesh["uv"] = None
    aircraft = merge_material_parts(aircraft)
    simplify(aircraft, meshoptimizer, preserve_livery=False, reduction=12)
    aircraft = [mesh for mesh in aircraft if len(mesh["f"])]

    with tempfile.TemporaryDirectory(prefix="aerotrack-b38m-") as folder:
        package = Path(folder) / AIRFRAME
        write_package(source, aircraft, package)
        prepare(package, B737_AIRFRAME)
        shutil.copyfile(package, RUNTIME / AIRFRAME)

    points = np.concatenate([mesh["p"] for mesh in aircraft])
    return dict(source=SOURCE.name, sha256=hashlib.sha256(source.raw).hexdigest(),
                attribution=source.doc["asset"]["extras"], runtime=AIRFRAME,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in aircraft),
                meshes=len(aircraft), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    record = convert(args.meshoptimizer)
    SOURCE.with_name("manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
