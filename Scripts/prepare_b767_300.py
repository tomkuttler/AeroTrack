#!/usr/bin/env python3
"""Prepare a white, static 767-300 from the supplied Icelandair 767-319."""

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


SOURCE = ROOT / "AssetSources/Models/B767/icelandair_boeing_767-319.glb"
AIRFRAME = "B767-300.usdz"
LENGTH_METERS = 54.94
WHITE = 9
# Navy stripe, titles, fin and winglets, yellow nacelles and stripe trim,
# the registration flags, and the color bands in the tail and winglet emblems.
LIVERY_MATERIALS = {11, 12, 16, 62, *range(67, 81)}
LINER_MATERIALS = {7, 19, 86}


def face_keys(mesh, *, reverse=False):
    """Compare coplanar triangles across material seams, retaining winding."""
    faces = mesh["f"][:, [0, 2, 1]] if reverse else mesh["f"]
    points = np.rint(mesh["p"][faces] * 100_000).astype(np.int32)
    x, y, z = points.transpose(2, 0, 1)
    first = np.lexsort((z, y, x), axis=1)[:, :1]
    ordered = np.take_along_axis(points, ((first + np.arange(3)) % 3)[..., None], axis=1)
    return [triangle.tobytes() for triangle in ordered]


def white_exterior(aircraft):
    for mesh in tuple(aircraft):
        if mesh["material"] == 17:
            # The red nose corner stencils share a slot with the beacons.
            faces = mesh["f"]
            stencils = (mesh["p"][faces, 2] < -24).all(axis=1)
            aircraft.append(dict(mesh, material=WHITE, f=faces[stencils]))
            mesh["f"] = faces[~stencils]

    # The airline artwork is inlaid in the shell. Reassign its triangles
    # to the fuselage paint before welding, so windows and panel cuts stay intact.
    paint_slots = LIVERY_MATERIALS | {WHITE}
    inside_skin = {
        key for mesh in aircraft if mesh["material"] in paint_slots
        for key in face_keys(mesh, reverse=True)
    }
    for mesh in aircraft:
        slot = mesh["material"]
        if slot in LIVERY_MATERIALS:
            mesh["material"] = WHITE
        if slot in LINER_MATERIALS:
            # The source duplicates exterior panels as inward-facing
            # dark triangles. Keep the liner where it backs actual openings.
            keep = np.array([key not in inside_skin for key in face_keys(mesh)])
            mesh["f"] = mesh["f"][keep]


def lighten_upper_wings(source, aircraft):
    materials = source.doc["materials"]
    first_slot = len(materials)
    # Change only upward-facing wing and flap surfaces. The flap material
    # also covers the window frames and portions of the lower wing.
    for mesh in tuple(aircraft):
        slot = mesh["material"]
        if slot not in (3, 5):
            continue
        faces = mesh["f"]
        x, _, z = mesh["p"][faces].mean(axis=1).T
        up = mesh["n"][faces, 1].mean(axis=1)
        upper = (abs(x) > 2.45) & (z > -9) & (z < 11) & (up > 0.42)
        pbr = materials[slot]["pbrMetallicRoughness"]
        shade = 0.84 if slot == 3 else 0.73
        materials.append(dict(pbrMetallicRoughness=dict(pbr, baseColorFactor=[shade, shade, shade, 1])))
        aircraft.append(dict(mesh, material=len(materials) - 1, f=faces[upper]))
        mesh["f"] = faces[~upper]
    return range(first_slot, len(materials))


def convert(meshoptimizer):
    source = GLB(SOURCE)
    aircraft = source.meshes(skip_lines=True)
    source_triangles = sum(len(mesh["f"]) for mesh in aircraft)
    # The scene uses +Y up and points the nose along +Z.
    pivot, scale = align(aircraft, (0.18, 0.25), LENGTH_METERS)
    white_exterior(aircraft)
    upper_wing_slots = lighten_upper_wings(source, aircraft)
    aircraft = merge_material_parts(aircraft)
    aircraft = [mesh for mesh in aircraft if len(mesh["f"])]
    contours = {3, 4, 5, WHITE, 18, *upper_wing_slots}
    simplify([mesh for mesh in aircraft if mesh["material"] in contours],
             meshoptimizer, preserve_livery=False, reduction=2)
    simplify([mesh for mesh in aircraft if mesh["material"] not in contours],
             meshoptimizer, preserve_livery=False, reduction=6)

    with tempfile.TemporaryDirectory(prefix="aerotrack-b763-") as temporary:
        package = Path(temporary) / AIRFRAME
        write_package(source, aircraft, package, normalize_png=True)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)

    points = np.concatenate([mesh["p"] for mesh in aircraft])
    return dict(source=SOURCE.name, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                sourceTriangles=source_triangles, omittedLineSegments=source.omitted_lines,
                triangles=sum(len(mesh["f"]) for mesh in aircraft), meshes=len(aircraft),
                sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to an installed simplifier module")
    record = convert(args.meshoptimizer)
    SOURCE.with_name("manifest.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
