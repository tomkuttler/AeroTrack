#!/usr/bin/env python3
"""Prepare the Lufthansa A321 and its unbranded variant for AeroTrack."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify
from paint_a32x_white import a321_white_atlases


SOURCE = ROOT / "AssetSources/OpenSource/A321"
LENGTH_METERS = 44.51
FILENAME = "A321_lufthansa.glb"
SOURCE_URL = "https://sketchfab.com/3d-models/210bc8e4dfa64bf3a7872692550aedaa"
VARIANTS = ("generic", "lufthansa")


def convert(variant, meshoptimizer, reference_directory):
    source = GLB(SOURCE / FILENAME)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source is Y-up with the nose pointing along +X.
    rotation = np.array([[0, 0, 1], [0, 1, 0], [-1, 0, 0]])
    pivot, scale = align(meshes, (0.16, 0.25), LENGTH_METERS, rotation)
    runtime = f"OpenSource-A321-{variant}.usdz"
    with tempfile.TemporaryDirectory(prefix="aerotrack-a321-") as folder:
        package = Path(folder) / runtime
        overrides = a321_white_atlases(source, package.parent) if variant == "generic" else None
        if reference_directory is not None:
            write_package(source, meshes, reference_directory / variant / runtime,
                          normalize_png=True, texture_overrides=overrides)
        meshes = merge_material_parts(meshes)
        simplify(meshes, meshoptimizer, preserve_livery=False, reduction=2)
        meshes = [mesh for mesh in meshes if len(mesh["f"])]
        write_package(source, meshes, package, normalize_png=True,
                      max_texture_size=1024, texture_overrides=overrides)
        shutil.copyfile(package, RUNTIME / runtime)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=FILENAME, sha256=hashlib.sha256(source.raw).hexdigest(),
                sourceURL=SOURCE_URL, runtime=runtime,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(axis=0).tolist(), points.max(axis=0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    parser.add_argument("--reference-directory", type=Path,
                        help="Optional directory for full-detail USDZs for visual comparison")
    parser.add_argument("--variant", choices=VARIANTS,
                        help="Regenerate only this variant and update its manifest entry")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    manifest = SOURCE / "manifest.json"
    records = [convert(variant, args.meshoptimizer, args.reference_directory)
               for variant in VARIANTS if args.variant is None or args.variant == variant]
    updated = {record["runtime"]: record for record in records}
    previous = json.loads(manifest.read_text()) if args.variant and manifest.exists() else []
    combined = {record["runtime"]: record for record in previous} | updated
    manifest.write_text(json.dumps(list(combined.values()), indent=2) + "\n")
    for record in records:
        print(f'{record["runtime"]}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
