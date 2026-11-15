#!/usr/bin/env python3
"""Fit the four reference Pegasus Airlines schemes to the bundled aircraft."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import zipfile

import numpy as np

from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_condor import PROFILES as CONDOR_PROFILES, exterior, mark, side_marks
from paint_discover import rgba
from paint_easyjet import tail_title
from paint_eurowings import sample_rgba
from paint_ita import resize
from paint_lufthansa_city import lettering
from paint_sunexpress import turkish_flag, write_decals
from paint_wizz_air import PROFILES as WIZZ_PROFILES, add_marks, edge, front_to_back_decal, tinted, tip_decals
from prepare_a319 import uv_triangle_samples
from prepare_a380 import ROOT, RUNTIME
from prepare_b747_400 import encode_jpeg
from prepare_profile_paint_uvs import MARKER, PANEL_HEIGHT, WIDTH, meshes, plane


ARTWORK = ROOT / "Scripts/Artwork/pegasus-airlines"
CEO = "A320-200"
NEO = "A320neo"
LONG_NEO = "A321neo"
BOEING = "B737-800"
YELLOW = np.array([253, 185, 19])


@dataclass(frozen=True)
class Profile:
    length: float
    title_z: float
    title_width: float
    # Start of yellow at the fin root, lower edge at the crown, and slope.
    tail: tuple[float, float, float] | None = None
    # Turkish flag longitudinal station and winglet badge span, station and height.
    flag_z: float | None = None
    tip_badge: tuple[float, float, float] | None = None
    # Door center Z, center Y, width and height in meters.
    doors: tuple[tuple[float, float, float, float], ...] = ()


PROFILES = {
    CEO: Profile(37.57, -7.55, 10.02),
    NEO: Profile(37.57, -8.13, 10.18, (10.53, 1.99, -.060), 7.30, (17.43, 4.12, 1.52),
                 ((-13.77, .59, .93, 1.97), (-4.35, .63, .49, .99), (-3.54, .63, .49, .99),
                  (10.82, .44, .96, 1.82))),
    LONG_NEO: Profile(44.51, -10.73, 10.12, (13.19, 2.19, -.060), 10.13, (18.60, 4.55, 1.37),
                      ((-17.02, .72, 1.00, 2.08), (-3.24, .60, .51, 1.00), (-2.32, .60, .51, 1.00),
                       (6.20, .52, .87, 1.69), (14.33, .70, 1.00, 1.99))),
    BOEING: Profile(39.50, -7.71, 12.12, (9.94, 1.79, .058), 8.52, (17.47, 4.98, 1.31),
                    ((-15.06, .41, .67, 1.64), (-2.69, .66, .54, 1.00), (-1.88, .66, .54, 1.00),
                     (12.27, .42, .69, 1.61))),
}


def svg_art(filename, width):
    svg = ARTWORK / filename
    image = read_png(subprocess.check_output(["rsvg-convert", "-w", str(width), str(svg)]), 4)
    rows, cols = np.nonzero(image[..., 3])
    return image[rows.min():rows.max()+1, cols.min():cols.max()+1]


def door_outline(width, height):
    # Millimeter units keep the stroke the same width on cabin and overwing doors.
    w, h = round(width*1000), round(height*1000)
    svg = f'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {w} {h}">
        <rect x="18" y="18" width="{w-36}" height="{h-36}" rx="100" fill="none"
              stroke="#df232d" stroke-width="31"/>
    </svg>'''
    return read_png(subprocess.check_output(["rsvg-convert", "-w", "185"], input=svg.encode()), 4)


def body_marks(airframe, profile, title):
    marks = [mark(profile.title_z, .55, profile.title_width, title)]
    if profile.flag_z is not None:
        flag_z = profile.flag_z
        marks.append(mark(flag_z, 1.17, .46, turkish_flag()))
        if airframe != BOEING:
            label = "AIRBUS A320neo" if airframe == NEO else "AIRBUS A321neo"
            ink = rgba(lettering(label, True), (71, 71, 73))
            marks.append(mark(flag_z - .78, -.05, 1.44, ink))
    for z, y, width, height in profile.doors:
        marks.append(mark(z, y, width, door_outline(width, height)))
    return marks


def tail_coverage(profile, y, z):
    if profile.tail is None:
        return np.zeros_like(y)
    start, floor, slope = profile.tail
    # Extend the fin paint onto its fillet while keeping the rear fuselage white.
    return edge(y - floor - slope * (z - start)) * edge(z - start + .16 * (y - floor))


def paint_profile(profile, text, parts, artwork, output):
    if MARKER not in text:
        raise ValueError(f"{NEO} requires side-profile paint UVs")
    panels = []
    for side in (-1, 1):
        x, y, z = plane(side).T
        coverage = tail_coverage(profile, y, z)
        pixels = np.full((len(y), 3), 255, dtype=np.uint8)
        use = coverage > 0
        for (left, top, right, bottom), _ in artwork:
            use |= (z >= left) & (z <= right) & (-y >= top) & (-y <= bottom)
        p = np.column_stack((x[use], y[use], z[use]))
        paint = tinted(pixels[use], YELLOW, coverage[use])
        pixels[use] = add_marks(p, paint, artwork, np.ones(use.sum()))
        # Curve-painted winglets use the reserved UV panel above the nose.
        pixels[(z > -21) & (z < -17.8) & (y > 4.40) & (y < 7.1)] = YELLOW
        panels.append(pixels.reshape(PANEL_HEIGHT, WIDTH, 3))
    atlas = np.concatenate(panels)
    swatch_x = round((WIDTH-1)*.01)
    swatch_y = round((len(atlas)-1)*.99)
    atlas[swatch_y-8:swatch_y+9, swatch_x-8:swatch_x+9] = 255
    png(output / "basecolor.png", atlas)
    used = {mesh["material"] for mesh in parts}
    return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in CONDOR_PROFILES[NEO].body_slots if slot in used}


def paint_atlases(airframe, profile, skin, package, text, artwork, decals, output):
    materials = {int(slot): block for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text)}
    recipe = {}
    with zipfile.ZipFile(package) as archive:
        for slot in sorted({mesh["material"] for mesh in skin}):
            path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', materials[slot])
            if path is None:
                continue
            data = archive.read(path[1])
            jpeg = path[1].endswith(".jpg")
            if jpeg:
                data = subprocess.check_output(["magick", "jpeg:-", "PNG32:-"], input=data)
            base = read_png(data, 4)

            def paint(_, p, base, marks):
                x, y, z = p.T
                span = abs(x)
                coverage = tail_coverage(profile, y, z) * (span < 1.93)
                if airframe == BOEING:
                    # The fuselage and fin share atlas pixels with other
                    # parts. Only the winglet islands are baked for the 737.
                    coverage = (span > 16.25) & (y > .59 + .23 * (span - 16.25))
                pixels = tinted(base, YELLOW, coverage)
                if airframe == CEO:
                    # Preserve the cabin windows and surface detail baked into the donor atlas.
                    opacity = np.clip((base[:, :3].mean(1) - 109) / 95, 0, 1) * (span < 2.27)
                    return add_marks(p, pixels, marks, opacity)
                return pixels

            mapped = [dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1]) for mesh in skin
                      if mesh["material"] == slot and mesh["uv"] is not None]
            result = bake(slot, base, mapped, artwork, paint=paint)
            if not np.array_equal(result, base):
                if jpeg:
                    filename = "basecolor.jpg"
                    (output / filename).write_bytes(encode_jpeg(result[..., :3].copy()))
                else:
                    filename = f"paint-{slot}.png"
                    png(output / filename, result)
                recipe[f"M{slot}"] = {"baseColor": filename}
            if airframe == BOEING:
                boeing_markings(decals, skin[0], base, artwork)
    return recipe


def boeing_markings(decals, mesh, base, artwork):
    left = min(box[0] for box, _ in artwork) - .1
    top = min(box[1] for box, _ in artwork) - .1
    right = max(box[2] for box, _ in artwork) + .1
    bottom = max(box[3] for box, _ in artwork) + .1
    width, height = round((right-left)*80), round((bottom-top)*80)
    points = mesh["p"]
    xy = points[:, [2, 1]] * [1, -1]
    uv = (xy - [left, top]) / [right-left, bottom-top]
    faces = mesh["f"]
    lateral = points[faces, 0].mean(1)
    normals = mesh["n"][faces, 0].mean(1)
    for side in (-1, 1):
        selected = (lateral * side > .68) & (abs(lateral) < 2.0) & (normals * side > .24)
        patch = dict(mesh, f=faces[selected])
        panel = np.zeros((height, width, 4), dtype=np.uint8)
        for box, image in artwork:
            x0, y0, x1, y1 = [round((value-origin)*80)
                              for value, origin in zip(box, (left, top, left, top))]
            stamp = resize(image, x1-x0, y1-y0)
            stamp = stamp[:, ::-1] if side > 0 else stamp
            visible = stamp[..., 3] > 0
            panel[y0:y1, x0:x1][visible] = stamp[visible]

        # Project the original glazing onto the decal's texture so the red
        # lettering follows the skin and leaves the original windows visible.
        original = np.column_stack((mesh["uv"] * [1, -1] + [0, 1], points[:, 0]*side))
        projection = dict(f=patch["f"], p=original, uv=uv)
        depth = np.full((height, width), -np.inf)
        opacity = np.ones((height, width))
        for rows, cols, samples in uv_triangle_samples(projection, width, height):
            u, v, x = samples.T
            nearest = x > depth[rows, cols]
            depth[rows[nearest], cols[nearest]] = x[nearest]
            rows, cols = rows[nearest], cols[nearest]
            rgb, _ = sample_rgba(base, u[nearest], v[nearest])
            opacity[rows, cols] = np.clip((rgb.mean(1) - 109) / 95, 0, 1)
        panel[..., 3] = np.rint(panel[..., 3] * opacity)
        front_to_back_decal(decals, [patch], panel, (left, top, right, bottom),
                            lambda _mesh, p, _n: np.ones(len(p), dtype=bool))


def boeing_fin(decals, parts, profile):
    bounds = (8.5, -9.3, 20.1, -1.32)
    left, top, right, bottom = bounds
    z, y = np.meshgrid(np.linspace(left, right, 704), np.linspace(-top, -bottom, 512))
    panel = rgba(np.rint(tail_coverage(profile, y, z) * 255).astype(np.uint8), YELLOW)

    def fin(_, points, __):
        x, y, z = points.mean(1).T
        return (abs(x) < 1.45) & (y > 1.53) & (z > 8.5)

    front_to_back_decal(decals, parts, panel, bounds, fin)


def add_winglets(airframe, profile, parts, horse, decals):
    if airframe in WIZZ_PROFILES:
        tip_decals(decals, parts, WIZZ_PROFILES[airframe], color=YELLOW)
    cutoff, z, y = profile.tip_badge
    tips = [mesh for mesh in parts if abs(mesh["p"][:, 0]).max() > cutoff]

    def outside(_, points, __, side):
        return points[:, :, 0].mean(1) * side > cutoff

    # Lift the stamp fractionally above the winglet's yellow paint decal.
    tips = [dict(mesh, p=mesh["p"] + .004*mesh["n"]) for mesh in tips]
    side_marks(decals, tips, [mark(z, y, .43, horse)], outside)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: rebuild all four")
    args = parser.parse_args()
    if unknown := set(args.airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    title = read_png((ARTWORK / "flypgs.png").read_bytes(), 4)
    tail = svg_art("pegasus.svg", 1120)
    horse = svg_art("winglet.svg", 380)

    for airframe in args.airframes or PROFILES:
        profile = PROFILES[airframe]
        artwork = body_marks(airframe, profile, title)
        with tempfile.TemporaryDirectory(prefix="aerotrack-pegasus-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            usd = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            skin = parts if airframe == BOEING else exterior(
                SimpleNamespace(airframe=airframe, profile=CONDOR_PROFILES[airframe]), parts)
            output = folder / "pegasus-airlines"
            output.mkdir()
            decals = []
            if airframe == NEO:
                recipe = paint_profile(profile, text, parts, artwork, output)
            else:
                recipe = paint_atlases(airframe, profile, skin, package, text, artwork, decals, output)
            if airframe == LONG_NEO:
                side_marks(decals, skin, artwork,
                           lambda _mesh, p, _n, side: p[:, :, 0].mean(1) * side > .62)
            if airframe == BOEING:
                boeing_fin(decals, parts, profile)
                skin = [dict(mesh, p=mesh["p"] + .004*mesh["n"]) for mesh in skin]
            tail_title(decals, skin, profile, tail, width=5.95, slope=48)
            if profile.tip_badge:
                add_winglets(airframe, profile, parts, horse, decals)
            write_decals(decals, folder, output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            shutil.copytree(output, RUNTIME / "Liveries" / airframe / "pegasus-airlines", dirs_exist_ok=True)
            print(f"{airframe}: wrote {len(recipe)} paint overrides and decals", flush=True)


if __name__ == "__main__":
    main()
