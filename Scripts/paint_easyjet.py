#!/usr/bin/env python3
"""Fit the standard easyJet ribbon and the two neo markings to the supplied Airbus references."""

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
from paint_a32x_white import clean_a319_identifiers
from paint_austrian import decal_mesh
from paint_condor import PROFILES as CONDOR_PROFILES, exterior, mark, side_marks
from paint_discover import rgba
from paint_ita import append_decal
from paint_sunexpress import write_decals
from paint_swiss import chord
from paint_wizz_air import (
    Engine, PROFILES as WIZZ_PROFILES, add_marks, clip_diagonal, edge,
    engine_decals, front_to_back_decal, tinted, tip_decals,
)
from prepare_a380 import ROOT, RUNTIME
from prepare_profile_paint_uvs import (
    BOTTOM, HALF_LENGTH, MARKER, PANEL_HEIGHT, TOP, WIDTH, horizontal_stabilizer_faces, meshes,
)


A319 = "A319-100"
A320_NEO = "A320neo"
ORANGE = np.array([249, 86, 5])
ARTWORK = ROOT / "Scripts/Artwork/easyjet"


@dataclass(frozen=True)
class Profile:
    length: float
    tail: float
    title: float
    ribbon_rise: float
    engine: Engine
    tip_span: float
    tip_part: str
    neo: tuple[str, float, float, float] | None = None


PROFILES = {
    A319: Profile(33.84, 8.67, -8.12, 9.55, Engine("Part0", 5.69, -2.17, 1.06, -7.12, -4.25), 16.79, "Part0"),
    "A320-200": Profile(37.57, 9.32, -9.83, 8.48, WIZZ_PROFILES["A320-200"].engine, 16.91, "Part27"),
    A320_NEO: Profile(37.57, 9.53, -9.94, 8.75, WIZZ_PROFILES[A320_NEO].engine, 17.30, "Part19",
                      ("320", 5.65, -.20, 6.57)),
    "A321neo": Profile(44.51, 12.74, -13.66, 7.64, WIZZ_PROFILES["A321neo"].engine, 18.15, "Part20",
                       ("321", 8.78, .02, 6.58)),
}


def raster_svg(filename, width):
    svg = (ARTWORK / filename).read_bytes()
    return read_png(subprocess.check_output(["rsvg-convert", "-w", str(width)], input=svg), 4)


def artwork():
    logo = raster_svg("easyjet.svg", 1120)
    rows, columns = np.nonzero(logo[..., 3])
    mask = logo[rows.min():rows.max()+1, columns.min():columns.max()+1, 3]
    return rgba(mask, (255, 255, 255))


def neo_artwork(model):
    svg = (ARTWORK / "neo.svg").read_text().replace("TYPE", model)
    large = subprocess.check_output(["rsvg-convert", "-w", "1040"], input=svg.encode())
    # The small badge under the flight deck uses outlined letters.
    small = b'''<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 91 33">
    <g fill="none" stroke="#74808a" stroke-width="1.15" stroke-linejoin="round">
      <path d="M3 30V3h4l17 20V3h4v27h-4L7 10v20zM32 3h23v4H37v7h16v4H37v8h19v4H32z"/>
      <ellipse cx="73" cy="16.5" rx="14" ry="13.5"/><ellipse cx="73" cy="16.5" rx="9.5" ry="9"/>
    </g></svg>'''
    badge = subprocess.check_output(["rsvg-convert", "-w", "225"], input=small)
    tilted = subprocess.check_output(["magick", "png:-", "-background", "none", "-rotate", "-10", "PNG32:-"],
                                     input=large)
    return read_png(tilted, 4), read_png(badge, 4)


def body_marks(profile, wordmark):
    result = [mark(profile.title, 1.28, 5.56, wordmark)]
    if profile.neo:
        model, z, y, width = profile.neo
        large, small = neo_artwork(model)
        result.extend([mark(z, y, width, large), mark(-profile.length / 2 + 2.98, -.02, .92, small)])
    return result


def stripe_coverage(profile, y, z):
    # Both edges converge low on the aft fuselage. The upper edge meets the
    # crown first and the lower edge meets the skin above the flight deck.
    rise = .245 - z / profile.length
    upper = -1.73 + profile.ribbon_rise * rise
    lower = -1.73 + 3.65 * rise
    nose_ribbon = edge(np.minimum(upper - y, y - lower)) * edge(rise * profile.length)
    tail = edge(z - profile.tail - .86 * y) * edge(profile.length / 2 - .45 - .15 * y - z)
    fin = edge(y - 2.19) * edge(z - profile.length * .27)
    tail = np.maximum(tail, fin)
    return np.maximum(nose_ribbon, tail)


def skin_parts(airframe, parts):
    if airframe != A319:
        return exterior(SimpleNamespace(airframe=airframe, profile=CONDOR_PROFILES[airframe]), parts)
    selected = []
    for mesh in parts:
        centers = mesh["p"][mesh["f"]].mean(1)
        body = (abs(centers[:, 0]) < 2.08) & (centers[:, 1] > -2.23)
        if mesh["material"] == 0:
            body &= ~horizontal_stabilizer_faces(mesh)
        selected.append(dict(mesh, f=mesh["f"][body]))
    return selected


def paint_profile(profile, text, parts, marks, output):
    if MARKER not in text:
        raise ValueError(f"{A320_NEO} requires side-profile paint UVs")
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, WIDTH)
    y = np.linspace(TOP, BOTTOM, PANEL_HEIGHT)
    panels = []
    for side in (-1, 1):
        zz, yy = np.meshgrid(z[::(-side)], y)
        panel = np.full((PANEL_HEIGHT, WIDTH, 3), 255, dtype=np.uint8)
        coverage = stripe_coverage(profile, yy, zz)
        use = coverage > 0
        for (left, top, right, bottom), _ in marks:
            use |= (zz >= left) & (zz <= right) & (-yy >= top) & (-yy <= bottom)
        p = np.column_stack((np.full(use.sum(), side), yy[use], zz[use]))
        paint = tinted(panel[use], ORANGE, coverage[use])
        panel[use] = add_marks(p, paint, marks, np.ones(use.sum()))
        # This region belongs to the curved winglets in the shared UV layout.
        panel[(zz > -21) & (zz < -17.8) & (yy > 4.40) & (yy < 7.1)] = ORANGE
        panels.append(panel)
    atlas = np.concatenate(panels)
    swatch_x = round((WIDTH-1)*.01)
    swatch_y = round((len(atlas)-1)*.99)
    atlas[swatch_y-8:swatch_y+9, swatch_x-8:swatch_x+9] = 255
    png(output / "basecolor.png", atlas)
    used = {mesh["material"] for mesh in parts}
    return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in CONDOR_PROFILES[A320_NEO].body_slots if slot in used}


def shared_ribbon(decals, profile, parts, base):
    # The A321neo reuses this part's UVs on the crown. Clip a paint surface
    # to the ribbon's two straight edges and retain the donor's skin texture.
    painted = []
    for mesh in parts:
        uv = mesh["uv"] * [1, -1] + [0, 1]
        triangles = np.column_stack((mesh["p"], mesh["n"], uv))[mesh["f"]]
        for rise, side in ((profile.ribbon_rise, -1), (3.65, 1)):
            scale = profile.length / rise
            triangles = clip_diagonal(triangles, .245 * profile.length - 1.73 * scale, -scale, side)
            if not len(triangles):
                break
        if len(triangles):
            normals = triangles[..., 3:6]
            painted.append(decal_mesh(triangles[..., :3] - .009 * normals, normals,
                                      triangles[..., 6:].reshape(-1, 2), len(decals)))
    if painted:
        pixels = base.reshape(-1, 4)
        image = tinted(pixels, ORANGE, np.ones(len(pixels))).reshape(base.shape)
        decals.append((image, painted))


def paint_atlases(airframe, profile, skin, archive, text, marks, decals, output):
    materials = {int(slot): block for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text)}
    recipe = {}
    for slot in sorted({mesh["material"] for mesh in skin} - {17}):
        path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', materials[slot])
        if path is None:
            continue
        base = read_png(archive.read(path[1]), 4)
        if airframe == A319 and slot == 0:
            base = clean_a319_identifiers(base)
        selected = [mesh for mesh in skin if mesh["material"] == slot and mesh["uv"] is not None]
        if airframe == "A321neo" and slot == 15:
            shared_ribbon(decals, profile, selected, base)
            continue

        def paint(_, p, base, art):
            _, y, z = p.T
            result = tinted(base, ORANGE, stripe_coverage(profile, y, z))
            if airframe != "A321neo":
                # Retain glazing and weathering in the original UV atlases.
                opacity = np.clip((base[:, :3].mean(1) - 109) / 95, 0, 1)
                return add_marks(p, result, art, opacity)
            return result

        mapped = [dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1]) for mesh in selected]
        result = bake(slot, base, mapped, marks, paint=paint)
        if not np.array_equal(result, base):
            filename = f"paint-{slot}.png"
            png(output / filename, result)
            recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def tail_title(decals, skin, profile, wordmark, *, width=5.80, slope=53):
    cy = 5.05
    leading, trailing = chord(skin, cy, lambda x: abs(x) < .8, profile.length * .25)
    cz = leading + .45 * (trailing - leading)
    height = width * wordmark.shape[0] / wordmark.shape[1]
    # The rising baseline follows the leading edge. Rotate the opposite way
    # on the starboard side so easyJet reads left to right on both fins.
    pad = 24
    image = np.pad(wordmark, ((pad, pad), (pad, pad), (0, 0)))
    width *= image.shape[1] / wordmark.shape[1]
    height *= image.shape[0] / wordmark.shape[0]
    for side in (-1, 1):
        angle = np.deg2rad(slope * side)
        sine, cosine = np.sin(angle), np.cos(angle)

        def uv(points):
            _, y, z = points.transpose(2, 0, 1)
            h, v = -side * (z - cz), cy - y
            return np.stack((.5 + (cosine*h + sine*v) / width,
                             .5 + (-sine*h + cosine*v) / height), axis=-1)

        def visible(mesh, points, normals):
            x, y, z = points.mean(1).T
            return (x * side > .008) & (y > 2.45) & (z > profile.length * .25) & (normals[:, :, 0].mean(1) * side > .20)

        if not append_decal(decals, skin, image, uv, visible):
            raise ValueError(f"No tail title faces on side {side}")


def belly_decals(decals, airframe, profile, parts, skin):
    if airframe == A320_NEO:
        selected = []
        for mesh in parts:
            if mesh["name"] not in ("Part8", "Part21", "Part22"):
                continue
            faces = mesh["f"]
            x, y, z = mesh["p"][faces].mean(1).T
            use = (abs(x) < 2.13) & (y < -1.58) & (z > -14.5) & (z < 13.0)
            if mesh["uv"] is not None:
                use &= np.isclose(mesh["uv"][faces], .01).all(axis=(1, 2))
            selected.append(dict(mesh, f=faces[use]))
    else:
        # The A321neo's fairing shares UVs with its otherwise white wing.
        selected = [mesh for mesh in skin if mesh["material"] == 17]
    left, top, right, bottom = -profile.length / 2, -2.5, profile.length / 2, 3.0
    z, y = np.meshgrid(np.linspace(left, right, 2056), np.linspace(-top, -bottom, 512))
    panel = rgba(np.rint(stripe_coverage(profile, y, z) * 255).astype(np.uint8), ORANGE)
    front_to_back_decal(decals, selected, panel, (left, top, right, bottom),
                        lambda _mesh, points, _normals: np.ones(len(points), dtype=bool))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: rebuild all four")
    args = parser.parse_args()
    if unknown := set(args.airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    wordmark = artwork()
    for airframe in args.airframes or PROFILES:
        profile = PROFILES[airframe]
        marks = body_marks(profile, wordmark)
        with tempfile.TemporaryDirectory(prefix="aerotrack-easyjet-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            usd = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            skin = skin_parts(airframe, parts)
            output = folder / "easyjet"
            output.mkdir()
            decals = []
            if airframe == A320_NEO:
                recipe = paint_profile(profile, text, parts, marks, output)
            else:
                with zipfile.ZipFile(package) as archive:
                    recipe = paint_atlases(airframe, profile, skin, archive, text, marks, decals, output)
            if airframe == "A321neo":
                side_marks(decals, skin, marks, lambda _mesh, p, _n, side: p[:, :, 0].mean(1) * side > .57)
            if profile.neo:
                belly_decals(decals, airframe, profile, parts, skin)
            tail_title(decals, skin, profile, wordmark)
            tip_decals(decals, parts, profile, color=ORANGE)
            engine_decals(decals, parts, profile.engine, color=ORANGE)
            write_decals(decals, folder, output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            shutil.copytree(output, RUNTIME / "Liveries" / airframe / "easyjet", dirs_exist_ok=True)
            print(f"{airframe}: wrote {len(recipe)} paint overrides and decals", flush=True)


if __name__ == "__main__":
    main()
