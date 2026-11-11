#!/usr/bin/env python3
"""Convert the supplied 737-8200 GLB to a white airframe and Ryanair paint."""

import argparse
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, expand_ink, image_bytes
from prepare_open_source_a320 import align, merge_material_parts, simplify


SOURCE = ROOT / "AssetSources/Models/B737/Boeing_737-8200_MAX_Ryanair.glb"
AIRFRAME = "B737-8200"
LIVERY = RUNTIME / "Liveries" / AIRFRAME / "ryanair"
LENGTH_METERS = 39.50
SPAN_METERS = 35.90
OMITTED_MATERIALS = {6, 13, 15, 16, 18, 19}  # Landing gear and alternate blurred fans.
# The body and wing roots already include closed gear panels.
OPEN_GEAR_DOORS = {14, 15, 16, 17, 122, 163}
PAINTS = {
    1: (0, "fuselage.jpg", (226, 228, 226)),
    2: (1, "airframe-details.jpg", (226, 228, 226)),
    9: (5, "winglets.jpg", (222, 222, 222)),
    11: (6, "nacelles.jpg", (191, 191, 191)),
}


def read_atlas(source, index, width, height):
    raw = subprocess.check_output(
        ["magick", "png:-", "-alpha", "off", "-colorspace", "sRGB",
         "-resize", f"{width}x{height}", "-depth", "8", "rgb:-"],
        input=image_bytes(source, index),
    )
    return np.frombuffer(raw, np.uint8).reshape(height, width, 3).copy()


def body_region(pixels, left, top, right, bottom):
    # Pixel coordinates are measured on the 660 × 1320 reference view.
    scale = pixels.shape[1] / 660
    x0, y0, x1, y1 = [round(value * scale) for value in (left, top, right, bottom)]
    return pixels[y0:y1, x0:x1]


def remove_registrations(body, details):
    # The main atlas depicts a Malta Air registration in Ryanair colors.
    # The second supplied atlas has the corresponding Ryanair Irish flags.
    for bounds in ((106, 451, 135, 560), (210, 451, 238, 560)):
        body_region(body, *bounds)[:] = body_region(details, *bounds)

    for atlas in (body, details):
        for bounds in ((114, 464, 131, 502), (211, 492, 227, 526)):
            body_region(atlas, *bounds)[:] = (226, 228, 226)
        # Individual fleet codes painted on the belly gear-door atlas islands.
        region = body_region(atlas, 633, 1241, 660, 1320)
        red, green, blue = region.astype(np.int16).transpose(2, 0, 1)
        lettering = (red > 98) & (np.abs(red - green) < 18) & (np.abs(blue - green) < 24)
        navy = (blue - red > 32) & (green < 80)
        erase = expand_ink(lettering, 1) & expand_ink(navy, 3)
        region[erase] = (5, 28, 73)


def white_atlas(pixels, paint, *, strip_flags=False):
    red, green, blue = pixels.astype(np.int16).transpose(2, 0, 1)
    navy = (blue - red > 24) & (blue - green > 16)
    gold = (red - blue > 46) & (green - blue > 27)
    white = pixels.copy()
    white[expand_ink(navy | gold, 2)] = paint
    if strip_flags:
        for bounds in ((115, 502, 131, 527), (210, 469, 227, 492)):
            body_region(white, *bounds)[:] = paint
    return white


def convert(meshoptimizer):
    source = GLB(SOURCE)
    aircraft = [part for index, part in enumerate(source.meshes())
                if part["material"] not in OMITTED_MATERIALS and index not in OPEN_GEAR_DOORS]
    align(aircraft, (0.25, 0.32), LENGTH_METERS)
    span = np.ptp(np.concatenate([part["p"][:, 0] for part in aircraft]))
    lateral_scale = SPAN_METERS / span
    for part in aircraft:
        part["p"][:, 0] *= lateral_scale
        part["n"][:, 0] /= lateral_scale
        part["n"] /= np.linalg.norm(part["n"], axis=1, keepdims=True)
        material = source.doc["materials"][part["material"]]
        if "baseColorTexture" not in material["pbrMetallicRoughness"]:
            part["uv"] = None

    aircraft = merge_material_parts(aircraft)
    simplify(aircraft, meshoptimizer, preserve_livery=False, reduction=8)
    aircraft = [part for part in aircraft if len(part["f"])]

    ryanair = {index: read_atlas(source, index, 1024, 2048 if index in (0, 1) else 1024)
               for index, _, _ in PAINTS.values()}
    remove_registrations(ryanair[0], ryanair[1])
    white = {}
    for index, _, paint in PAINTS.values():
        white[index] = encode_jpeg(white_atlas(ryanair[index], paint, strip_flags=index in (0, 1)))
        source.doc["images"][index]["mimeType"] = "image/jpeg"
    # The source exterior paint and cabin windows have zero roughness. Ease
    # the mirror finish to keep the surface readable in the app's lighting.
    for slot in (*PAINTS, 4, 8):
        source.doc["materials"][slot]["pbrMetallicRoughness"]["roughnessFactor"] = 0.35

    with tempfile.TemporaryDirectory(prefix="aerotrack-b737-8200-") as temporary:
        package = Path(temporary) / f"{AIRFRAME}.usdz"
        write_package(source, aircraft, package, normalize_png=True, max_texture_size=1024,
                      texture_overrides=white)
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / package.name)

    LIVERY.mkdir(parents=True, exist_ok=True)
    recipe = {}
    for slot, (index, filename, _) in PAINTS.items():
        (LIVERY / filename).write_bytes(encode_jpeg(ryanair[index]))
        recipe[f"M{slot}"] = {"baseColor": filename}
    (LIVERY / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
    triangles = sum(len(mesh["f"]) for mesh in aircraft)
    print(f"{AIRFRAME}: {triangles:,} triangles, {LENGTH_METERS:.2f} m long, {SPAN_METERS:.2f} m span")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--meshoptimizer", required=True, type=Path,
                        help="Path to meshoptimizer's meshopt_simplifier.js")
    args = parser.parse_args()
    if not args.meshoptimizer.is_file():
        parser.error("--meshoptimizer must point to the installed simplifier module")
    convert(args.meshoptimizer)


if __name__ == "__main__":
    main()
