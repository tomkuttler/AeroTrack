#!/usr/bin/env python3
"""Build the white Boeing 737-800 and Ryanair paint from the supplied GLB."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, expand_ink, image_bytes
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/Models/B737/B737-800_Ryanair.glb"
AIRFRAME = "B737-800"
LIVERY = RUNTIME / "Liveries" / AIRFRAME / "ryanair"
ATLAS_SIZE = 2048
LENGTH_METERS = 39.50
SPAN_METERS = 35.80
# The fuselage mesh already supplies closed panels. These primitives are the
# separate extended main gear, nose gear and nose gear doors.
EXTENDED_GEAR_PARTS = {13, 14, 15, 23, 24, 25}


def ryanair_atlas(source):
    raw = subprocess.check_output(
        ["magick", "png:-", "-alpha", "off", "-colorspace", "sRGB",
         "-resize", f"{ATLAS_SIZE}x{ATLAS_SIZE}!", "-depth", "8", "rgb:-"],
        input=image_bytes(source, 0),
    )
    pixels = np.frombuffer(raw, np.uint8).reshape(ATLAS_SIZE, ATLAS_SIZE, 3).copy()

    # Remove the individual registration on each side. Coordinates refer to
    # the 1350 px atlas view. Sample the neighboring skin at the same height.
    for left, top, right, bottom, near, far in (
        (197, 351, 217, 395, 190, 195),
        (436, 353, 457, 398, 460, 466),
    ):
        x0, y0, x1, y1, donor0, donor1 = [
            round(value * ATLAS_SIZE / 1350) for value in (left, top, right, bottom, near, far)
        ]
        region = pixels[y0:y1, x0:x1]
        rgb = region.astype(np.int16)
        glazing = rgb[:, :, 2] - rgb[:, :, 0] > 14
        ink = expand_ink((rgb.max(axis=2) < 225) & ~glazing, 2) & ~glazing
        donor = np.median(pixels[y0:y1, donor0:donor1], axis=1).astype(np.uint8)
        region[ink] = np.broadcast_to(donor[:, None], region.shape)[ink]
    return pixels


def white_atlas(pixels):
    red, green, blue = pixels.astype(np.float32).transpose(2, 0, 1)
    # The airline's navy is less green than the blue-green windows. Preserve
    # the glass and markings in other colors, along with neutral surface detail.
    blue_chroma = blue - red
    navy = np.clip((blue - green - 0.42 * blue_chroma - 1) / 7, 0, 1)
    navy *= np.clip((blue_chroma - 5) / 17, 0, 1)
    yellow = np.clip((green - blue - 8) / 35, 0, 1)
    yellow *= np.clip((red - blue - 20) / 35, 0, 1)
    strength = np.maximum(navy, yellow)

    # Leave modulation from the painted panels while matching adjacent skin.
    navy_white = 234 + np.clip((green - 52) * 0.18, -12, 4)
    gold_white = 234 + np.clip((green - 191) * 0.14, -9, 4)
    white = np.where(navy > yellow, navy_white, gold_white)
    repaint = pixels * (1 - strength[:, :, None]) + white[:, :, None] * strength[:, :, None]

    def region(left, top, right, bottom):
        x0, y0, x1, y1 = [round(value * ATLAS_SIZE / 1350) for value in (left, top, right, bottom)]
        return np.s_[y0:y1, x0:x1]

    # Where the tail harp blends into the navy, the pigments become almost
    # neutral. Paint across these edges as well.
    for bounds in ((86, 51, 192, 155), (457, 51, 564, 157)):
        tail = region(*bounds)
        harp = expand_ink(yellow[tail] > 0.65, 4)
        repaint[tail][harp] = 234

    # Clear the lettering fringes beside the cabin windows. Mask the glass
    # separately because some windows sit inside the wordmark.
    glazing = (blue_chroma > 18) & (green - red > 11) & (blue - green < 0.41 * blue_chroma)
    for bounds in ((39, 715, 178, 1167), (455, 718, 614, 1165)):
        titles = region(*bounds)
        edge = expand_ink(navy[titles] > 0.65, 3) & ~expand_ink(glazing[titles], 1)
        repaint[titles][edge] = 234
    return np.rint(repaint).astype(np.uint8)


def convert():
    source = GLB(SOURCE)
    parts = source.meshes()
    aircraft = [part for index, part in enumerate(parts) if index not in EXTENDED_GEAR_PARTS]
    # The source has its nose pointing along +Z and is already upright.
    align(aircraft, (0.25, 0.32), LENGTH_METERS)
    # The source is about 0.86 m narrow after matching the published length.
    span = np.ptp(np.concatenate([part["p"][:, 0] for part in aircraft]))
    lateral_scale = SPAN_METERS / span
    for part in aircraft:
        part["p"][:, 0] *= lateral_scale
        part["n"][:, 0] /= lateral_scale
        part["n"] /= np.linalg.norm(part["n"], axis=1, keepdims=True)
    aircraft = merge_material_parts(aircraft)

    ryanair = ryanair_atlas(source)
    white = encode_jpeg(white_atlas(ryanair))
    source.doc["images"][0]["mimeType"] = "image/jpeg"
    with tempfile.TemporaryDirectory(prefix="aerotrack-b738-") as temporary:
        package = Path(temporary) / f"{AIRFRAME}.usdz"
        write_package(source, aircraft, package, normalize_png=True, max_texture_size=1024,
                      texture_overrides={0: white})
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / package.name)

    LIVERY.mkdir(parents=True, exist_ok=True)
    (LIVERY / "basecolor.jpg").write_bytes(encode_jpeg(ryanair))
    (LIVERY / "materials.json").write_text(json.dumps({"M0": {"baseColor": "basecolor.jpg"}}, indent=2) + "\n")
    triangles = sum(len(mesh["f"]) for mesh in aircraft)
    print(f"{AIRFRAME}: {triangles:,} triangles, {LENGTH_METERS:.2f} m long, {SPAN_METERS:.2f} m span")


if __name__ == "__main__":
    convert()
