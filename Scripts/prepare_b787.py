#!/usr/bin/env python3
"""Prepare the Lufthansa and plain white 787-9 Dreamliner variants."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/OpenSource/B787"
LENGTH_METERS = 62.80


def white_variant(meshes):
    """Repaint colored shell faces and remove the separate welcome decal."""
    result = []
    for mesh in meshes:
        material = mesh["material"]
        if material == 49:  # Lufthansa welcome placards
            continue
        if material in {34, 46, 47, 50, 53}:  # Navy paint, titles, crane, flags and emblems
            result.append(dict(mesh, material=25))
            continue
        if material in {14, 23, 29, 37, 54, 57}:
            x, y, z = mesh["p"][mesh["f"]].mean(axis=1).T
            if material in {14, 29, 57}:  # Nose emblems share colors with mechanical details
                markings = (np.abs(x) > 1.75) & (y > 0.28) & (y < 0.91) & (z > -27.20) & (z < -26.55)
            else:  # Placard backing and registration flags
                placard = (np.abs(x) > 2.3) & (y > 0.2) & (y < 1.1) & (z < -12) & (z > -26)
                flag = (np.abs(x) > 2.7) & (y > -0.4) & (y < 0.1) & (z > 14) & (z < 15.2)
                markings = placard | flag
            if not markings.any():
                result.append(mesh)
                continue
            for faces, paint in ((mesh["f"][~markings], material), (mesh["f"][markings], 25)):
                if len(faces):
                    used, indices = np.unique(faces, return_inverse=True)
                    result.append(dict(mesh, material=paint, p=mesh["p"][used], n=mesh["n"][used],
                                       f=indices.reshape(-1, 3)))
            continue
        result.append(mesh)
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path, help="Path to meshoptimizer/index.js")
    args = parser.parse_args()

    filename = "lufthansa_boeing_787-9_dreamliner.glb"
    runtime = "OpenSource-B787-9-lufthansa.usdz"
    white_runtime = "OpenSource-B787-9-white.usdz"
    source = GLB(SOURCE / filename)
    meshes = source.meshes(skip_lines=True)
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The source has +Y up and its nose points along +Z.
    pivot, scale = align(meshes, (0.26, 0.34), LENGTH_METERS, np.diag([-1, 1, -1]))
    meshes = merge_material_parts(meshes)

    # Reduce the CAD parts below and away from the cabin, where geometry
    # carries the titles, windows, doors and paint seams.
    details = [mesh for mesh in meshes if mesh["material"] in {1, 7, 14, 17, 18, 22}]
    simplify(details, args.meshoptimizer, preserve_livery=False, reduction=5)
    meshes = [mesh for mesh in meshes if len(mesh["f"])]
    white_meshes = white_variant(meshes)

    with tempfile.TemporaryDirectory(prefix="aerotrack-b787-") as temporary:
        folder = Path(temporary)
        package = folder / runtime
        write_package(source, meshes, package, normalize_png=True)
        white_package = folder / "white" / white_runtime
        write_package(source, white_meshes, white_package, normalize_png=True)
        for variant in (package, white_package):
            shutil.copyfile(variant, RUNTIME / variant.name)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    record = dict(source=filename, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=runtime,
                  whiteRuntime=white_runtime, whiteTriangles=sum(len(mesh["f"]) for mesh in white_meshes),
                  sourceTriangles=source_triangles, omittedLineSegments=source.omitted_lines,
                  triangles=sum(len(mesh["f"]) for mesh in meshes), meshes=len(meshes),
                  sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                  bounds=[points.min(0).tolist(), points.max(0).tolist()])
    (SOURCE / "manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{runtime}: {source_triangles:,} → {record["triangles"]:,} triangles')
    print(f'{white_runtime}: {record["whiteTriangles"]:,} triangles')


if __name__ == "__main__":
    main()
