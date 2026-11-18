#!/usr/bin/env python3
"""Fit the two TUIfly blue-wave reference schemes to the bundled 737s."""

import json
from pathlib import Path
import subprocess
import tempfile
import zipfile

import numpy as np

from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_condor import mark, side_marks
from paint_discover import rgba
from paint_ita import linear_display_p3
from paint_lufthansa_cargo import german_flag
from paint_lufthansa_city import lettering
from paint_sunexpress import detail_decal, edge, stamp, tint, write_decals
from prepare_a380 import ROOT, RUNTIME
from prepare_b747_400 import encode_jpeg
from prepare_e190 import shell_components
from prepare_profile_paint_uvs import B737_PAINT_SLOTS, B737_TOP, MARKER, PANEL_HEIGHT, WIDTH, meshes, plane


NG = "B737-800"
MAX = "B737-MAX-8"
LOGO = ROOT / "Scripts/Artwork/tuifly/tui.svg"
RED = (228, 15, 30)
NAVY = (15, 37, 76)
PALE_BLUE = (155, 218, 249)
MAX_BLUE = (159, 222, 248)
WHITE = (231, 231, 231)

# Stations along the mesh and the lower edge of the blue field, traced from
# each photograph. Z increases aft and Y increases toward the crown.
STATIONS = (-19.75, -18.5, -17, -15.1, -13.1, -11.1, -9, -7, -5, -3,
            -1, .9, 2.8, 4.7, 6.6, 8.5, 10.4, 12.4, 14.4, 16.4, 18.3, 19.75)
WAVE = {
    NG: (-.66, -1.02, -1.33, -1.49, -1.45, -1.19, -.66, -.12, .48, 1.03,
         1.38, 1.46, 1.28, .96, .55, .08, -.34, -.56, -.45, -.12, .37, .88),
    MAX: (-.44, -.72, -.87, -.98, -.97, -.74, -.33, .13, .59, 1.11,
          1.44, 1.49, 1.32, 1.02, .60, .12, -.18, -.35, -.27, .02, .51, .92),
}
NAVY_STATIONS = (3.4, 4.8, 6.2, 8, 9.8, 11.6, 13.8, 15.8, 17.8, 19.8)
NAVY_EDGE = (2.31, 2.07, 1.76, 1.42, 1.15, 1.00, 1.04, 1.14, 1.29, .75)


def artwork():
    mask = read_png(subprocess.check_output(["rsvg-convert", "-w", "1000", str(LOGO)]), 4)[..., 3]
    whitespace = np.flatnonzero(~mask.any(0))
    split = whitespace[np.argmin(abs(whitespace - mask.shape[1] * .58))]

    def trim(alpha):
        y, x = np.nonzero(alpha)
        return rgba(alpha[y.min():y.max() + 1, x.min():x.max() + 1], RED)

    return {
        "smile": trim(mask[:, :split]),
        "title": trim(mask[:, split:]),
        "flag": german_flag(),
        "website": rgba(lettering("TUI.COM", True), (18, 19, 26)),
        NG: rgba(lettering("BOEING 737-800", True), (247, 248, 249)),
        MAX: rgba(lettering("BOEING 737 MAX 8", True), (247, 248, 249)),
    }


def fuselage(airframe, color, x, y, z, art, opacity, shade):
    wave = edge(y - np.interp(z, STATIONS, WAVE[airframe]))
    upper, lower = ((74, 151, 231), (108, 188, 249)) if airframe == NG else ((51, 172, 230), (106, 210, 249))
    highlight = np.clip((2.02 - y) / 1.60, 0, 1)[:, None]
    blue = np.array(upper) + (np.array(lower) - upper) * highlight
    tint(color, blue * shade, wave * opacity)

    dark = edge(y - np.interp(z, NAVY_STATIONS, NAVY_EDGE))
    tint(color, np.array(NAVY) * shade, dark * wave * opacity)
    root = np.interp(z, (8.5, 11, 14.5, 19.8), (2.15, 2.09, 2.03, 1.86))
    fin = edge(y - root) * edge(z - 8.4)
    tint(color, np.array(PALE_BLUE if airframe == NG else MAX_BLUE) * shade, fin * opacity)

    stamp(color, x, y, z, art["title"], -12.43, .73 if airframe == NG else .60, 3.35, opacity, aspect=.94)
    stamp(color, x, y, z, art["smile"], 16.23, 4.61, 2.75, fin * opacity)
    stamp(color, x, y, z, art["flag"], 10.51, 1.31, .49, opacity)
    stamp(color, x, y, z, art[airframe], 9.79, .21, 2.05 if airframe == NG else 2.23, opacity)


def ng_shell(mesh):
    p = mesh["p"]
    stabilizer = np.zeros(len(p), dtype=bool)
    for component in shell_components(mesh):
        x, _, z = p[component].T
        # Exclude both complete stabilizers while keeping the blue skin
        # immediately around their roots.
        if z.min() > 13 and np.ptp(x) > 4 and abs(x).max() > 5:
            stabilizer[component] = True
    faces = mesh["f"][~stabilizer[mesh["f"]].any(1)]
    return dict(mesh, f=faces, uv=mesh["uv"] * [1, -1] + [0, 1])


def ng_atlas(source, parts, art, output):
    with zipfile.ZipFile(source) as archive:
        jpeg = archive.read("0/texture-0.jpg")
    base = read_png(subprocess.check_output(["magick", "jpeg:-", "PNG32:-"], input=jpeg), 4)
    shells = [ng_shell(mesh) for mesh in parts]

    def paint(_, points, pixels, artwork):
        x, y, z = points.T
        span = abs(x)
        color = pixels[:, :3].astype(float)
        lightness = color.mean(1)
        # Leave the original glazing and dark panel details visible.
        opacity = np.clip((lightness - 95) / 104, 0, 1)
        fuselage(NG, color, x, y, z, artwork, opacity * (span < 1.92),
                 np.clip(lightness / 238, .56, 1.05)[:, None])
        return np.column_stack((color.round().clip(0, 255), pixels[:, 3:])).astype(np.uint8)

    painted = bake(0, base, shells, art, paint=paint)
    (output / "basecolor.jpg").write_bytes(encode_jpeg(painted[..., :3].copy()))
    return {"M0": {"baseColor": "basecolor.jpg"}}


def max_atlas(text, art, output):
    if MARKER not in text:
        raise ValueError(f"{MAX} requires side-profile paint UVs")
    panels = []
    for side in (-1, 1):
        x, y, z = plane(side, top=B737_TOP).T
        color = np.broadcast_to(WHITE, (x.size, 3)).astype(np.float32)
        fuselage(MAX, color, x, y, z, art, np.ones(x.size), 1)
        panels.append(color.round().astype(np.uint8).reshape(PANEL_HEIGHT, WIDTH, 3))
    atlas = np.concatenate(panels)
    # The wings and stabilizers share this reserved neutral swatch.
    atlas[-36:-14, 30:54] = WHITE
    png(output / "basecolor.png", atlas)
    recipe = {f"M{slot}": {"baseColor": "basecolor.png"} for slot in B737_PAINT_SLOTS}
    # The lower blades have a dedicated material and carry solid pale blue.
    recipe["M13"] = {"baseColorLinearP3": linear_display_p3(MAX_BLUE), "metalness": 0, "roughness": .48}
    return recipe


def engine_titles(decals, parts, art, airframe):
    z, y, width = (-4.17, -1.72, 2.45) if airframe == NG else (-4.47, -1.72, 2.57)

    def cowl(_, points, __, side):
        x = points[..., 0].mean(1) * side
        return (x > 4.96) & (x < 6.40)

    side_marks(decals, parts, [mark(z, y, width, art["website"])], cowl)


def max_wingtips(decals, parts, art):
    def tip(mesh, points):
        x, y, _ = points.mean(1).T
        return (mesh["material"] in (12, 20)) & (abs(x) > 16.43) & (y > .49)

    for side in (-1, 1):
        def paint(color, y, z, opacity):
            tint(color, MAX_BLUE, opacity)
            stamp(color, np.full(z.size, side), y, z, art["smile"], 4.54, 1.27, .57, opacity)

        detail_decal(decals, parts, (2.90, 6.10), (-.60, 2.94), paint, tip, side)


def main():
    art = artwork()
    for airframe in (NG, MAX):
        source = RUNTIME / f"{airframe}.usdz"
        with tempfile.TemporaryDirectory(prefix="aerotrack-tuifly-") as directory:
            folder = Path(directory)
            usd = folder / "base.usda"
            subprocess.run(["usdcat", str(source), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            output = RUNTIME / "Liveries" / airframe / "tuifly"
            output.mkdir(parents=True, exist_ok=True)
            recipe = ng_atlas(source, parts, art, output) if airframe == NG else max_atlas(text, art, output)
            decals = []
            engine_titles(decals, parts, art, airframe)
            if airframe == MAX:
                max_wingtips(decals, parts, art)
            write_decals(decals, folder, output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            print(f"{airframe}: wrote TUIfly paint and decals", flush=True)


if __name__ == "__main__":
    main()
