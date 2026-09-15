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
GENERIC_FUSELAGE = 3
VARIANTS = (
    ("generic", "A321.glb", "1ab7435f44674e21ad9c0ce12bb0ea72", 1, 6),
    ("lufthansa", "A321_lufthansa.glb", "210bc8e4dfa64bf3a7872692550aedaa", -1, 2),
)


def prepare_generic_materials(source, meshes):
    """Restore the white finish, cockpit panes and engine fans."""
    materials = source.doc["materials"]
    fuselage = next(mesh for mesh in meshes if mesh["material"] == GENERIC_FUSELAGE)
    fuselage["uv"] = None  # Rebuild the invalid source coordinates after simplification.
    materials[GENERIC_FUSELAGE]["pbrMetallicRoughness"]["roughnessFactor"] = 0.44

    def paint(name, color, roughness, metallic=0):
        materials.append(dict(name=name, doubleSided=True, pbrMetallicRoughness=dict(
            baseColorFactor=[*color, 1], roughnessFactor=roughness, metallicFactor=metallic,
        )))
        return len(materials) - 1

    # These are linear RGB values for the source model's separate static parts.
    glass = paint("Cockpit glazing", (0.015, 0.035, 0.052), 0.28)
    fan = paint("Engine fan", (0.075, 0.09, 0.105), 0.46, 0.18)
    materials[0]["pbrMetallicRoughness"]["roughnessFactor"] = 0.47
    materials[2]["pbrMetallicRoughness"] = dict(baseColorFactor=[0.87, 0.87, 0.87, 1],
                                              roughnessFactor=0.43, metallicFactor=0)
    for mesh in meshes:
        if mesh["material"] == 1:
            mesh["material"] = fan
            mesh["uv"] = None
        elif mesh["material"] == 2:
            mesh["uv"] = None
        elif mesh["material"] == 0:
            low, high = mesh["p"].min(axis=0), mesh["p"].max(axis=0)
            # The separate cockpit panes sit above the forward fuselage.
            if low[2] > -20.8 and high[2] < -18.9 and low[1] > 0.38 and high[1] > 0.9:
                mesh["material"] = glass
    return glass


def project_fuselage_artwork(meshes):
    """Wrap the source atlas's two side strips around the aligned fuselage."""
    fuselage = next(mesh for mesh in meshes if mesh["material"] == GENERIC_FUSELAGE)
    points, faces = fuselage["p"], fuselage["f"]
    # Give both sides independent vertices along the join so a triangle cannot
    # interpolate between the port and starboard rows in the texture atlas.
    starboard = points[faces, 0].mean(axis=1) > 0
    used, remap = np.unique(faces + starboard[:, None] * len(points), return_inverse=True)
    indices = used % len(points)
    x, y, z = points[indices].T
    angle = np.arctan2(y, np.abs(x))
    u = 0.015 + (z / LENGTH_METERS + 0.5) * 0.96
    # The window rows are at V 0.288 and 0.712. Place them above the centerline.
    v = np.where(used >= len(points), 0.748, 0.324) - angle * 0.14
    fuselage.update(p=points[indices], n=fuselage["n"][indices],
                    uv=np.column_stack([u, v]), f=remap.reshape(-1, 3))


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

    preserve_materials = set()
    if variant == "generic":
        preserve_materials = {GENERIC_FUSELAGE, prepare_generic_materials(source, meshes)}
    meshes = merge_material_parts(meshes)
    # Keep the repaired fuselage and cockpit geometry intact around the artwork.
    simplified = [mesh for mesh in meshes if mesh["material"] not in preserve_materials]
    simplify(simplified, meshoptimizer, preserve_livery=False, reduction=reduction)
    meshes = [mesh for mesh in meshes if len(mesh["f"])]
    if variant == "generic":
        project_fuselage_artwork(meshes)
    with tempfile.TemporaryDirectory(prefix="aerotrack-a321-") as folder:
        package = Path(folder) / runtime
        write_package(source, meshes, package, normalize_png=True,
                      max_texture_size=2048 if variant == "generic" else 1024)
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
    parser.add_argument("--variant", choices=["generic", "lufthansa"],
                        help="Regenerate only this variant and update its manifest entry")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    manifest = SOURCE / "manifest.json"
    records = [convert(*variant, args.meshoptimizer, args.reference_directory)
               for variant in VARIANTS if args.variant is None or args.variant == variant[0]]
    updated = {record["source"]: record for record in records}
    previous = json.loads(manifest.read_text()) if args.variant and manifest.exists() else []
    combined = {record["source"]: record for record in previous} | updated
    manifest.write_text(json.dumps(list(combined.values()), indent=2) + "\n")
    for record in records:
        print(f'{record["runtime"]}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')


if __name__ == "__main__":
    main()
