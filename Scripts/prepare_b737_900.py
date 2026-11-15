#!/usr/bin/env python3
"""Repaint the supplied Boeing 737-900 demonstrator and bundle the white airframe."""

from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, expand_ink, image_bytes
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/Models/B737/B737-900.glb"
AIRFRAME = "B737-900.usdz"
ATLAS_SIZE = 2048
LENGTH_METERS = 42.11
SPAN_METERS = 34.32


def atlas_box(bounds):
    """Translate the authoring view coordinates to the texture resolution."""
    return tuple(round(value * ATLAS_SIZE / 1450) for value in bounds)


def clear_lettering(rgb, bounds):
    x0, y0, x1, y1 = atlas_box(bounds)
    # Interpolate from the same columns above and below each title so
    # fuselage shading and vertical panel joins continue through the repair.
    above = np.median(rgb[y0-4:y0, x0:x1], axis=0)
    below = np.median(rgb[y1:y1+4, x0:x1], axis=0)
    weight = np.linspace(0, 1, y1-y0)[:, None, None]
    rgb[y0:y1, x0:x1] = above + weight * (below - above)


def clear_stripe(rgb, chroma, paint, bounds, edge, toward_white):
    x0, y0, x1, y1 = atlas_box(bounds)
    columns = np.arange(x0, x1)
    rows = np.arange(y0, y1)[:, None]
    stations, elevations = np.asarray(edge).T * (ATLAS_SIZE / 1450)
    estimate = np.interp(columns, stations, elevations)
    red = (chroma[y0:y1, x0:x1] > 28) & (abs(rows-estimate) < 17)
    last_red = np.where(red, rows * toward_white, -ATLAS_SIZE).max(0)
    found = last_red > -ATLAS_SIZE
    boundary = np.interp(columns, columns[found], last_red[found] * toward_white)

    # Sample the original white skin beside the stripe. Use that shade
    # through the blue field and its white pinstripe for a continuous finish.
    sample_rows = np.rint(boundary).astype(int) + np.arange(6, 14)[:, None] * toward_white
    white = np.median(rgb[sample_rows, columns], axis=0).mean(1)
    # Door sills and other dark stencils sometimes touch the sampling
    # band. Keep them from casting streaks through the repainted belly.
    white = np.clip(white, 191, 212)
    neighborhood = np.lib.stride_tricks.sliding_window_view(np.pad(white, 32, mode="edge"), 65)
    white = np.convolve(np.pad(np.median(neighborhood, axis=1), 18, mode="edge"),
                        np.full(37, 1 / 37), mode="valid")
    into_white = (rows - boundary) * toward_white
    area = (into_white < 4) & (paint[y0:y1, x0:x1] | (into_white > -36))
    region = rgb[y0:y1, x0:x1]
    region[area] = np.broadcast_to(white, area.shape)[area, None]


def white_atlas(source):
    data = subprocess.check_output(
        ["magick", "jpeg:-", "-colorspace", "sRGB", "-depth", "8", "rgb:-"],
        input=image_bytes(source, 0),
    )
    rgb = np.frombuffer(data, np.uint8).reshape(ATLAS_SIZE, ATLAS_SIZE, 3).astype(np.float32)
    red, green, blue = rgb.transpose(2, 0, 1)

    # Paint out the demonstrator's saturated blue while retaining the
    # low-chroma window glass, metal, and surface shading in this atlas.
    navy = (blue - np.maximum(red, green)) > 37
    stripe = np.zeros_like(navy)
    for bounds in ((0, 58, 997, 78), (0, 357, 997, 375),
                   (0, 498, 1047, 640), (0, 669, 1047, 821),
                   (1075, 584, 1425, 878), (45, 1146, 319, 1450)):
        x0, y0, x1, y1 = atlas_box(bounds)
        stripe[y0:y1, x0:x1] = True
    red_chroma = red - np.maximum(green, blue)
    red_paint = stripe & (red_chroma > 31)
    paint = expand_ink(navy | red_paint, 3)
    shade = 224 + np.clip((green - 23) * .32, -10, 10)
    rgb[paint] = shade[paint, None]

    clear_stripe(rgb, red_chroma, paint, (0, 0, 995, 78), ((0, 70), (995, 70)), 1)
    clear_stripe(rgb, red_chroma, paint, (0, 359, 995, 438), ((0, 368), (995, 368)), -1)
    clear_stripe(rgb, red_chroma, paint, (0, 438, 1040, 642),
                 ((0, 511), (630, 510), (726, 517), (788, 547), (848, 607), (887, 638)), 1)
    clear_stripe(rgb, red_chroma, paint, (0, 670, 1040, 898),
                 ((0, 809), (625, 811), (721, 804), (789, 772), (850, 709), (879, 681)), -1)

    # Match the separate belly insert to the adjacent repainted shell.
    x0, y0, x1, y1 = atlas_box((1256, 0, 1450, 504))
    insert = rgb[y0:y1, x0:x1]
    insert[paint[y0:y1, x0:x1]] -= 25

    # The interleaved demonstration titles include gray and black ink, and
    # their pale anti-aliased edges need the same treatment as solid letters.
    for bounds in (
        (100, 91, 174, 111), (101, 328, 175, 346),
        (253, 139, 305, 149), (275, 288, 326, 297),
        (300, 149, 685, 173), (298, 262, 685, 287),
        (124, 585, 475, 614), (125, 702, 479, 733),
        (599, 599, 676, 623), (597, 695, 676, 720),
    ):
        clear_lettering(rgb, bounds)
    return np.rint(rgb).clip(0, 255).astype(np.uint8)


def convert():
    source = GLB(SOURCE)
    parts = source.meshes()
    # The mesh is already gear-up, with +Y up and the nose pointing +Z.
    align(parts, (.18, .37), LENGTH_METERS)
    span = np.ptp(np.concatenate([part["p"][:, 0] for part in parts]))
    lateral_scale = SPAN_METERS / span
    for part in parts:
        part["p"][:, 0] *= lateral_scale
        part["n"][:, 0] /= lateral_scale
        part["n"] /= np.linalg.norm(part["n"], axis=1, keepdims=True)
        if part["name"] == "Object_9":
            # The fin's oversized 737 artwork covers most of its two UV
            # islands. Give the separate fin a solid paint material.
            part["material"] = 2
            part["uv"] = None
    aircraft = merge_material_parts(parts)
    for material in source.doc["materials"]:
        pbr = material["pbrMetallicRoughness"]
        pbr["baseColorFactor"] = [1, 1, 1, 1]
        pbr["roughnessFactor"] = .50
    source.doc["materials"].append({"pbrMetallicRoughness": {
        "baseColorFactor": [.75, .75, .75, 1], "roughnessFactor": .5, "metallicFactor": 0,
    }})

    with tempfile.TemporaryDirectory(prefix="aerotrack-b739-") as directory:
        package = Path(directory) / AIRFRAME
        write_package(source, aircraft, package, texture_overrides={0: encode_jpeg(white_atlas(source))})
        subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
        shutil.copyfile(package, RUNTIME / AIRFRAME)
    triangles = sum(len(mesh["f"]) for mesh in aircraft)
    print(f"{AIRFRAME}: {triangles:,} triangles, {LENGTH_METERS:.2f} m long, {SPAN_METERS:.2f} m span")


if __name__ == "__main__":
    convert()
