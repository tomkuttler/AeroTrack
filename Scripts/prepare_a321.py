#!/usr/bin/env python3
"""Prepare the supplied generic and Lufthansa A321s for AeroTrack."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/OpenSource/A321"
LENGTH_METERS = 44.51
VARIANTS = (
    ("generic", "A321.glb", "1ab7435f44674e21ad9c0ce12bb0ea72", 1, 6),
    ("lufthansa", "A321_lufthansa.glb", "210bc8e4dfa64bf3a7872692550aedaa", -1, 2),
)


def convert(variant, filename, source_id, direction, reduction, meshoptimizer, reference_directory):
    source = GLB(SOURCE / filename)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source models point along opposite ends of the X axis.
    rotation = np.array([[0, 0, -direction], [0, 1, 0], [direction, 0, 0]])
    pivot, scale = align(meshes, (0.16, 0.25), LENGTH_METERS, rotation)
    runtime = f"OpenSource-A321-{variant}.usdz"
    if reference_directory is not None:
        write_package(source, meshes, reference_directory / variant / runtime, normalize_png=True)

    meshes = merge_material_parts(meshes)
    simplify(meshes, meshoptimizer, preserve_livery=False, reduction=reduction)
    meshes = [mesh for mesh in meshes if len(mesh["f"])]
    with tempfile.TemporaryDirectory(prefix="aerotrack-a321-") as folder:
        package = Path(folder) / runtime
        write_package(source, meshes, package, normalize_png=True, max_texture_size=1024)
        shutil.copyfile(package, RUNTIME / runtime)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(),
                sourceURL=f"https://sketchfab.com/3d-models/{source_id}", runtime=runtime,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    parser.add_argument("--reference-directory", type=Path,
                        help="Optional directory for full-detail USDZs for visual comparison")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    records = [convert(*variant, args.meshoptimizer, args.reference_directory) for variant in VARIANTS]
    (SOURCE / "manifest.json").write_text(json.dumps(records, indent=2) + "\n")
    for record in records:
        print(f'{record["runtime"]}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
