#!/usr/bin/env python3
"""Prepare the white E195-E2 from the supplied Luxair GLB."""

import argparse
import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, expand_ink, image_bytes
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/Models/Embraer195/Embraer_E195_E-2_Luxair.glb"
AIRFRAME = "E195-E2.usdz"
LENGTH_METERS = 41.60
WHITE = 230


def white_atlas(source):
    size = 2048
    raw = subprocess.check_output(
        ["magick", "png:-", "-alpha", "off", "-resize", f"{size}x{size}!",
         "-colorspace", "sRGB", "-depth", "8", "rgb:-"],
        input=image_bytes(source, 0),
    )
    pixels = np.frombuffer(raw, np.uint8).reshape(size, size, 3).copy()

    def region(left, top, right, bottom):
        # Coordinates refer to a 1080 px reference view of the exterior atlas.
        x0, y0, x1, y1 = [round(value * size / 1080) for value in (left, top, right, bottom)]
        return pixels[y0:y1, x0:x1]

    def replace_ink(area, color, *, solid=False):
        red, green, blue = area.astype(np.int16).transpose(2, 0, 1)
        if color == "blue":
            chroma = np.minimum(blue - red, green - red)
            brightness = blue
            original = 198
        else:
            chroma = red - np.maximum(green, blue)
            brightness = red
            original = 174
        ink = chroma > 12
        fringe = expand_ink(ink, 2) & (chroma > 2)
        if solid:
            # Keep the slight shading of access panels in the blue and red
            # paint, while matching the surrounding white when the colors meet.
            detail = np.clip(brightness - original, -26, 15) * 0.32
            area[ink] = np.rint(WHITE + detail[ink, None])
            area[fringe & ~ink] = WHITE
        else:
            area[fringe] = WHITE

    for bounds in ((395, 373, 543, 548), (626, 185, 779, 429)):
        replace_ink(region(*bounds), "red", solid=True)
    for bounds in ((424, 207, 585, 329), (591, 34, 747, 145)):
        replace_ink(region(*bounds), "blue", solid=True)
    # The white tail emblems are painted on top of the former red fields.
    region(435, 460, 467, 505)[:] = WHITE
    region(707, 276, 739, 323)[:] = WHITE
    replace_ink(region(0, 752, 389, 1080), "blue")
    for bounds in ((824, 602, 865, 654), (850, 827, 891, 879)):
        region(*bounds)[:] = WHITE  # Nacelle emblems
    for bounds in ((339, 1030, 355, 1062), (340, 953, 355, 984)):
        replace_ink(region(*bounds), "red")  # Lion emblems and corner marks by the nose
    for bounds in ((85, 1056, 139, 1066), (85, 976, 139, 986)):
        region(*bounds)[:] = WHITE  # Luxembourg Airlines subtitles and flags
    return encode_jpeg(pixels)


def convert(meshoptimizer):
    # The source node transforms are the gear-up pose. The GLB reader drops
    # the rigid animation clips, then flattens those transforms to static meshes.
    source = GLB(SOURCE, discard_animations=True)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    # The wheel assemblies and their lights sit inside closed gear doors.
    aircraft = [mesh for mesh in meshes if mesh["material"] not in (1, 2)]
    pivot, scale = align(aircraft, (0.13, 0.24), LENGTH_METERS, np.eye(3))
    aircraft = merge_material_parts(aircraft)
    simplify(aircraft, meshoptimizer, preserve_livery=False, reduction=3)

    atlas = white_atlas(source)
    source.doc["images"][0]["mimeType"] = "image/jpeg"
    with tempfile.TemporaryDirectory(prefix="aerotrack-e295-") as temporary:
        package = Path(temporary) / AIRFRAME
        write_package(source, aircraft, package, normalize_png=True, max_texture_size=512,
                      texture_overrides={0: atlas})
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)

    points = np.concatenate([mesh["p"] for mesh in aircraft])
    return dict(source=SOURCE.name, sha256=hashlib.sha256(source.raw).hexdigest(), runtime=AIRFRAME,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in aircraft),
                meshes=len(aircraft), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()], pose="gear up")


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
