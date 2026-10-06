#!/usr/bin/env python3
"""Build the static, meter-scale 777-300ER from the supplied GLB."""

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


SOURCE = ROOT / "AssetSources/Models/B777/Boeing_777-300ER.glb"
AIRFRAME = "B777-300ER.usdz"
LENGTH_METERS = 73.90


def prepare_textures(source):
    original_images, original_textures = source.doc["images"], source.doc["textures"]
    images, textures, overrides = [], [], {}
    for material in source.doc["materials"]:
        # The preview surface uses the G and B channels of the packed map.
        # Drop the separate AO images and zero out the unused atlas channel.
        material.pop("occlusionTexture", None)
        pbr = material["pbrMetallicRoughness"]
        # Force RGB even for the neutral wing atlas. SceneKit can try to
        # create an unsupported R8Unorm_sRGB texture for grayscale JPEGs.
        for owner, key, size, mime_type, output in (
            (pbr, "baseColorTexture", 2048, "image/jpeg", (
                "-colorspace", "sRGB", "-type", "TrueColor",
                "-sampling-factor", "4:4:4", "-quality", "93", "jpeg:-")),
            (pbr, "metallicRoughnessTexture", 1024, "image/png", (
                "-channel", "R", "-evaluate", "set", "0", "+channel", "PNG24:-")),
            (material, "normalTexture", 1024, "image/png", ("PNG24:-",)),
        ):
            info = owner[key]
            texture = original_textures[info["index"]]
            image = original_images[texture["source"]]
            view = source.doc["bufferViews"][image["bufferView"]]
            start = view["byteOffset"]
            index = len(images)
            overrides[index] = subprocess.run(
                ["magick", "png:-", "-alpha", "off", "-resize", f"{size}x{size}>",
                 "-depth", "8", "-strip", *output],
                input=source.binary[start:start + view["byteLength"]], stdout=subprocess.PIPE, check=True,
            ).stdout
            images.append(dict(image, mimeType=mime_type))
            textures.append(dict(texture, source=index))
            info["index"] = index
    source.doc.update(images=images, textures=textures)
    return overrides


def convert(meshoptimizer):
    source = GLB(SOURCE, allow_bind_pose=True)
    aircraft = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in aircraft)
    # The source has +Y up and the nose points along +Z.
    pivot, scale = align(aircraft, (0.13, 0.28), LENGTH_METERS)
    aircraft = merge_material_parts(aircraft)
    # Simplify the densely modeled engines and gear. Preserve the fuselage,
    # fin, doors, stabilizers and wing geometry at their source detail.
    details = [mesh for mesh in aircraft if mesh["material"] in {3, 5}]
    simplify(details, meshoptimizer, preserve_livery=False, reduction=3)

    with tempfile.TemporaryDirectory(prefix="aerotrack-b77w-") as temporary:
        package = Path(temporary) / AIRFRAME
        write_package(source, aircraft, package, texture_overrides=prepare_textures(source))
        shutil.copyfile(package, RUNTIME / AIRFRAME)

    points = np.concatenate([mesh["p"] for mesh in aircraft])
    return dict(source=SOURCE.name, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in aircraft),
                meshes=len(aircraft), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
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
