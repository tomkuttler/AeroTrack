#!/usr/bin/env python3
"""Bake generic Eurowings paint for the Airbus family and 737 MAX 8."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import re
import subprocess
import tempfile
from types import SimpleNamespace
import zipfile

import numpy as np

from paint_a320 import png, read_png
from paint_a32x_white import clean_a319_identifiers
from paint_a321neo_lufthansa import bake
from paint_lufthansa_city import lettering
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_profile_paint_uvs import (
    B737_AIRFRAME, B737_PAINT_SLOTS, B737_TOP, MARKER, PANEL_HEIGHT, TOP, WIDTH,
    horizontal_stabilizer_faces, meshes, plane,
)


REFERENCES = ROOT / "AssetSources/Airlines/Eurowings"
BURGUNDY = np.array([150, 26, 82])
CYAN = np.array([0, 159, 201])
TAIL_VIEWBOX = (1025, -20, 1555, 370)


@dataclass(frozen=True)
class Profile:
    reference: str
    length: float
    fin_height: float
    crown: int
    belly: int
    flag_x: int
    slots: tuple[int, ...]
    fin_sweep: float = 0.0


PROFILES = {
    "A319-100": Profile("A319-100", 33.84, 8.06, 455, 773, 1431, (0, 1)),
    "A320-200": Profile("A320-200", 37.57, 8.01, 201, 342, 759, (0,)),
    "A320neo": Profile("A320neo", 37.57, 7.96, 201, 342, 759, tuple(range(66, 78))),
    "A321": Profile("A321-200", 44.51, 7.75, 201, 342, 997, (0, 1, 2, 3, 12, 14, 15, 16)),
    "A321neo": Profile("A321neo", 44.51, 7.69, 201, 342, 992, (0, 1, 5, 14, 15, 16, 17, 18)),
    B737_AIRFRAME: Profile("A320neo", 39.50, 9.0, 201, 342, 818, B737_PAINT_SLOTS, fin_sweep=14),
}


def tail_artwork():
    """Trace the swoops and their color breaks from the A321neo tail profile."""
    left, top, right, bottom = TAIL_VIEWBOX
    paths = (
        # Silver under the upper swoosh and between the two burgundy panels.
        ("#C6C3C4", "M 1330,80 C 1382,96 1452,72 1491,32 L 1498,64 "
                    "C 1456,91 1384,100 1330,86 Z"),
        ("#C6C3C4", "M 1458,174 L 1412,234 L 1350,270 L 1321,322 L 1242,340 "
                    "C 1314,294 1347,260 1380,218 Z"),
        ("#BFC0C1", "M 1104,256 C 1153,276 1192,261 1225,239 L 1268,177 "
                    "C 1251,210 1214,250 1175,263 C 1142,275 1117,268 1104,256 Z"),
        # Cyan repeats at the fin tip and the forward edge of the aft fuselage.
        ("#00A0CA", "M 1390,-25 L 1496,-25 L 1480,5 C 1475,49 1446,73 1411,83 "
                    "C 1389,90 1367,90 1348,85 L 1328,80 Z"),
        ("#88D0E5", "M 1390,-25 L 1509,-25 L 1482,2 L 1348,85 L 1328,80 Z"),
        ("#00A0CA", "M 1103,257 L 1151,200 C 1190,197 1230,208 1273,171 "
                    "C 1230,223 1198,250 1167,262 C 1145,272 1119,268 1103,257 Z"),
        ("#88D0E5", "M 1103,257 L 1151,200 C 1190,197 1210,202 1234,193 Z"),
        # Broad fin sweep and the separate stripe on the tailcone.
        ("#9B2057", "M 1159,355 L 1318,153 C 1359,108 1385,110 1458,107 "
                    "L 1322,275 C 1297,307 1279,318 1231,329 L 1180,352 Z"),
        ("#B31A5E", "M 1160,354 L 1255,234 L 1390,191 L 1322,275 "
                    "C 1297,306 1279,318 1231,329 L 1180,352 Z"),
        ("#791843", "M 1159,355 L 1192,313 L 1342,251 L 1322,275 "
                    "C 1297,306 1279,318 1231,329 L 1180,352 Z"),
        ("#9B2057", "M 1311,314 L 1336,272 C 1373,225 1418,210 1458,215 "
                    "C 1478,216 1493,221 1501,224 L 1466,279 Z"),
        ("#771440", "M 1311,314 L 1336,272 L 1498,223 L 1466,279 Z"),
    )
    commands = ["magick", "-size", f"{(right-left)*2}x{(bottom-top)*2}", "xc:none",
                "-draw", f"scale 2,2 translate {-left},{-top} " +
                " ".join(f"fill '{color}' path '{path}'" for color, path in paths), "PNG32:-"]
    return read_png(subprocess.run(commands, check=True, stdout=subprocess.PIPE).stdout, 4)


def mark_mask(image, box, *, cyan=False):
    left, top, right, bottom = box
    r, g, b, alpha = image[top:bottom, left:right].astype(float).transpose(2, 0, 1)
    chroma = np.minimum(g - r, b - r) if cyan else np.minimum(r - g, 2 * (b - g))
    return np.rint(np.clip((chroma - 8) / (105 if cyan else 112), 0, 1) * alpha).astype(np.uint8)


def flag_artwork():
    flags = np.zeros((40, 152, 4), dtype=np.uint8)
    flags[:, :64] = (27, 44, 110, 255)
    flags[:13, 83:] = (20, 20, 22, 255)
    flags[13:27, 83:] = (206, 35, 46, 255)
    flags[27:, 83:] = (250, 198, 33, 255)
    y, x = np.ogrid[:40, :152]
    for angle in np.arange(12) * np.pi / 6:
        center_x = 31.5 + 12 * np.cos(angle)
        center_y = 19.5 + 12 * np.sin(angle)
        flags[(x-center_x)**2 + (y-center_y)**2 < 1.4**2] = (252, 204, 29, 255)
    return flags


def artwork(profile, image, tail):
    is_a319 = profile.reference == "A319-100"
    title = (450, 471, 947, 565) if is_a319 else (199, 207, 418, 252)
    # The A321-200 mesh has a longer replicated door UV island under the
    # end of the reference title. Shorten the title to clear the door.
    title_bounds = (199, 207, 395, 252) if profile.reference == "A321-200" else title
    nose = (169, 602, 248, 660) if is_a319 else (78, 266, 114, 292)
    fx = profile.flag_x
    scale = (profile.belly - profile.crown) / 141
    fy = profile.crown + 28 * scale
    group_x = fx - 9 * scale
    return (
        tail,
        (
            (title_bounds, mark_mask(image, title), BURGUNDY),
            (nose, mark_mask(image, nose), BURGUNDY),
            (nose, mark_mask(image, nose, cyan=True), CYAN),
            ((fx, fy, fx + 38*scale, fy + 11*scale), flag_artwork(), None),
            ((group_x, fy + 34*scale, group_x + 45*scale, fy + 40*scale),
             lettering("Member of"), (106, 120, 126)),
            ((group_x, fy + 44*scale, group_x + 101*scale, fy + 53*scale),
             lettering("LUFTHANSA GROUP", True), (97, 113, 121)),
        )
    )


def blend(color, ink, alpha):
    color += (ink - color) * alpha


def sample_rgba(image, u, v):
    height, width = image.shape[:2]
    x = np.rint(np.clip(u, 0, 1) * (width - 1)).astype(int)
    y = np.rint(np.clip(v, 0, 1) * (height - 1)).astype(int)
    rgba = image[y, x]
    inside = (u >= 0) & (u <= 1) & (v >= 0) & (v <= 1)
    return rgba[:, :3], rgba[:, 3:] / 255 * inside[:, None]


def paint(profile, width, positions, base, art):
    x, y, z = positions.T
    color = base[:, :3].astype(float)
    # Use the existing atlas to keep dark windows, door seals, and panel shading.
    brightness = color.mean(1, keepdims=True)
    paintable = np.clip((brightness - 100) / 105, 0, 1)
    shade = np.clip(brightness / 239, 0.45, 1.065)
    tail, marks = art

    body = np.abs(x) < 2.25
    aft = np.flatnonzero(body & (z > profile.length / 2 - 13.9))
    if aft.size:
        left, top, right, bottom = TAIL_VIEWBOX
        # Use a common distance from the tailcone. Stretch the fin artwork
        # between the crown and fin tip so the top color reaches the edge.
        tx = 1508 + (z[aft] - profile.length / 2) * (1508 / 44.51)
        # The 737 cap is farther aft than the Airbus cap in this projection.
        tx -= profile.fin_sweep * np.clip((y[aft] - 5.75) / 3.25, 0, 1)
        ty = np.where(y[aft] > 2.05, 201 - 198 * (y[aft] - 2.05) / (profile.fin_height - 2.05),
                      201 + 141 * (2.05 - y[aft]) / 4.10)
        ink, alpha = sample_rgba(tail, (tx-left)/(right-left), (ty-top)/(bottom-top))
        portion = color[aft]
        blend(portion, ink * shade[aft], alpha * paintable[aft])
        color[aft] = portion

    sides = np.flatnonzero(body & (abs(x) > .72))
    if sides.size:
        ref_x = (z[sides] / profile.length + .5) * width
        ref_y = profile.crown + (2.05 - y[sides]) * (profile.belly - profile.crown) / 4.1
        portion = color[sides]
        for (left, top, right, bottom), image, ink in marks:
            u = (ref_x - left) / (right - left)
            # Mirror the projection, so the title and group name read on both sides.
            u = np.where(x[sides] < 0, u, 1 - u)
            v = (ref_y - top) / (bottom - top)
            if ink is None:
                ink, alpha = sample_rgba(image, u, v)
            else:
                alpha = sample(image, u, v)
            blend(portion, ink, alpha * paintable[sides])
        color[sides] = portion
    return np.column_stack((np.rint(np.clip(color, 0, 255)).astype(np.uint8), base[:, 3:]))


def baked_textures(airframe, profile, package, folder, painter, output):
    ascii_path = folder / f"{airframe}.usda"
    subprocess.run(["usdcat", str(package), "-o", str(ascii_path)], check=True)
    text = ascii_path.read_text()
    if airframe in ("A320neo", B737_AIRFRAME):
        if MARKER not in text:
            raise ValueError(f"{airframe} must have side-profile paint UVs")
        # Match the 737's solid linear 0.8 paint in the sRGB texture.
        shade, top = (231, B737_TOP) if airframe == B737_AIRFRAME else (255, TOP)
        white = np.full((PANEL_HEIGHT * WIDTH, 3), shade, dtype=np.uint8)
        panels = [painter(0, plane(side, top=top), white, None).reshape(PANEL_HEIGHT, WIDTH, 3)
                  for side in (-1, 1)]
        png(output / "basecolor.png", np.concatenate(panels))
        slots = {m["material"] for _, m in meshes(text)}
        return {f"M{slot}": {"baseColor": "basecolor.png"} for slot in profile.slots if slot in slots}

    parts = [mesh for _, mesh in meshes(text) if mesh["material"] in profile.slots]
    material_text = {int(slot): block for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text)}
    recipe = {}
    with zipfile.ZipFile(package) as archive:
        for slot in profile.slots:
            block = material_text[slot]
            base_texture = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', block)
            if base_texture is None:
                continue
            original = read_png(archive.read(base_texture[1]), 4)
            base = clean_a319_identifiers(original) if airframe == "A319-100" else original
            selected = []
            for mesh in parts:
                if mesh["material"] != slot:
                    continue
                if airframe == "A320-200" and mesh["name"] not in {"Part0", "Part10"}:
                    # The A320-200 has separate fuselage and rudder meshes.
                    # Keep the stabilizers and their inboard roots white.
                    continue
                mesh["uv"][:, 1] = 1 - mesh["uv"][:, 1]
                if mesh["p"][:, 2].max() > 14 and np.ptp(mesh["p"][:, 0]) > 5:
                    mesh["f"] = mesh["f"][~horizontal_stabilizer_faces(mesh)]
                selected.append(mesh)
            pixels = bake(slot, base, selected, None, paint=painter)
            if not np.array_equal(pixels, original):
                filename = f"paint-{slot}.png"
                png(output / filename, pixels)
                recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def write_a320neo_belly_liner(folder, output):
    """Cover the colored inside of the crown through gaps in the aft belly."""
    # Keep the liner entirely within the fuselage cross-section. Only its
    # downward face is visible through the small openings in the base mesh.
    skin = SimpleNamespace(doc={"materials": [{"pbrMetallicRoughness": {
        "baseColorFactor": [1, 1, 1, 1], "metallicFactor": 0, "roughnessFactor": .6,
    }}]})
    liner = dict(
        material=0, uv=None,
        p=np.array([[-1.87, -.22, 6.6], [1.87, -.22, 6.6], [1.46, -.22, 11.8], [-1.46, -.22, 11.8]]),
        n=np.tile([0, -1, 0], (4, 1)),
        f=np.array([[0, 1, 2], [0, 2, 3]]),
    )
    package = folder / "decals.usdz"
    write_package(skin, [liner], package)
    (output / package.name).write_bytes(package.read_bytes())


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: rebuild all Eurowings variants")
    args = parser.parse_args()
    airframes = args.airframes or PROFILES
    if unknown := set(airframes).difference(PROFILES):
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")

    tail = tail_artwork()
    with tempfile.TemporaryDirectory(prefix="aerotrack-eurowings-") as temporary:
        for airframe in airframes:
            profile = PROFILES[airframe]
            image = read_png((REFERENCES / f"{profile.reference}.png").read_bytes(), 4)
            width = np.nonzero(image[:, :, 3] > 128)[1].max() + 1
            art = artwork(profile, image, tail)

            def painter(_, positions, base, _art):
                return paint(profile, width, positions, base, art)

            output = RUNTIME / "Liveries" / airframe / "eurowings"
            output.mkdir(parents=True, exist_ok=True)
            recipe = baked_textures(airframe, profile, RUNTIME / f"{airframe}.usdz", Path(temporary), painter, output)
            if not recipe:
                raise ValueError(f"{airframe} has no repainted materials")
            if airframe == "A320neo":
                write_a320neo_belly_liner(Path(temporary), output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            print(f"{airframe}: {len(recipe)} paint slots", flush=True)


if __name__ == "__main__":
    main()
