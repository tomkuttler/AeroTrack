#!/usr/bin/env python3
"""Fit Lufthansa's centenary crane to the existing AeroTrack meshes. See LIVERIES.md."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import subprocess
import tempfile
from zipfile import ZipFile

import numpy as np

from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_austrian import decal_mesh
from paint_discover import flags, rgba
from paint_ita import append_decal, linear_display_p3, resize
from paint_lufthansa_city import ARTWORK, lettering
from paint_sunexpress import write_decals
from prepare_a380 import RUNTIME
from prepare_e190 import shell_components
from prepare_profile_paint_uvs import BOTTOM, HALF_LENGTH, PANEL_HEIGHT, TOP, WIDTH, meshes

NAVY = (14, 26, 61)
WHITE = (249, 250, 252)
SILVER = (156, 169, 184)


@dataclass(frozen=True)
class Profile:
    length: float
    center: float
    radius: float
    tail: tuple  # z, y, diameter
    title: float  # start station from nose, in meters
    registration: str = ""


PROFILES = {
    "A320neo": Profile(37.57, 0, 2.04, (15.54, 4.45, 2.85), 6.05),
    "A350-900": Profile(66.80, 1.79, 3.06, (28.24, 8.34, 4.10), 8.94, "D-AIXL"),
    "A350-1000": Profile(73.78, 0, 3.00, (31.77, 6.74, 3.95), 9.10, "D-AIFA"),
    "B787-9": Profile(62.80, 0, 3.00, (26.44, 6.60, 4.08), 7.72, "D-ABPU"),
}


def vector(width, height, view, paths):
    svg = f'<svg xmlns="http://www.w3.org/2000/svg" width="{width}" height="{height}" viewBox="{view}" preserveAspectRatio="none">{paths}</svg>'
    return read_png(subprocess.check_output(["rsvg-convert"], input=svg.encode()), 4)[..., 3]


def artwork():
    # Normalized side elevation. The white wing runs over the crown and
    # down to the wing root. Both sides use the same nose-to-tail direction.
    bird = vector(4000, 800, "0 0 1000 200", """
        <path d="M111 42 L172 50 L188 40 L377 66 L364 82 L275 72
        C360 114 437 97 474 -12 L751 -12
        C657 -3 647 62 577 101 C614 129 661 148 723 160
        L708 177 C598 162 481 136 382 119 C300 105 221 77 122 67 Z"/>
        """)
    # Reconstruct the silver 100 and its inset crane from the A380 belly mark.
    hundred = vector(1300, 650, "0 0 650 325", """
        <defs><mask id="cut"><rect width="650" height="325" fill="white"/>
        <path d="M0 269 Q130 181 255 170 L319 235 L375 301 L290 325 H0Z"/></mask></defs>
        <g mask="url(#cut)"><path d="M60 6h68v275H60z"/>
        <rect x="181" y="35" width="174" height="246" rx="87" fill="none" stroke="black" stroke-width="67"/></g>
        <rect x="440" y="35" width="174" height="246" rx="87" fill="none" stroke="black" stroke-width="67"/>
        <path d="M0 308 C78 276 135 205 255 183 L268 196 Q212 201 165 235
        Q204 266 278 258 L288 266 L209 268 L220 276 L294 272 L302 280
        L224 285 L232 292 L309 287 L316 295 L239 301 L245 307 L321 301
        L331 310 Q268 322 194 316 Q156 249 99 266 L63 286 L68 290
        L107 273 L112 278 L32 315 L24 310 L0 318Z"/>
        """)
    art = {name: rgba(read_png((ARTWORK / f"{name}.png").read_bytes(), 4)[..., 3], WHITE)
           for name in ("crane", "wordmark", "alliance")}
    art.update(bird=rgba(bird, WHITE), hundred=rgba(hundred, SILVER),
               years=rgba(lettering("1926 | 2026", True), SILVER), flags=flags())
    return art


def side_panel(name, art, side):
    p = PROFILES[name]
    r, center = p.radius, p.center
    half = HALF_LENGTH if name == "A320neo" else p.length / 2 + .3
    top, bottom = (TOP, BOTTOM) if name == "A320neo" else (p.tail[1] + 6, center - r - 1.2)
    height = PANEL_HEIGHT if name == "A320neo" else round(WIDTH * (top - bottom) / (2 * half))
    panel = np.full((height, WIDTH, 3), NAVY, dtype=np.uint8)

    def stamp(image, z, y, width, h=None, *, readable=False):
        h = h or width * image.shape[0] / image.shape[1]
        left = round((half + z - width / 2) * WIDTH / (2 * half))
        row = round((top - y - h / 2) * height / (top - bottom))
        w, h = round(width * WIDTH / (2 * half)), round(h * height / (top - bottom))
        ink = resize(image, w, h)
        if readable and side > 0:
            ink = ink[:, ::-1]
        layer = panel[row:row+h, left:left+w]
        layer[:] = np.rint(layer + (ink[..., :3].astype(float) - layer) * (ink[..., 3:] / 255))

    stamp(art["bird"], 0, center, p.length, 2.12 * r)
    if side < 0:
        # The belly projection reverses vertical orientation. On the side,
        # the crane belongs at the top left of the 100, as on the A380.
        stamp(art["hundred"][::-1], .145*p.length, center + .12*r, 2.37*r, 1.17*r)
    else:
        stamp(art["years"], .143*p.length, center + .37*r, .238*p.length, .54*r, readable=True)
    stamp(art["crane"], *p.tail)
    stamp(art["wordmark"], p.title - p.length/2 + .75*r, center - .16*r, 1.50*r, readable=True)
    stamp(art["alliance"], -p.length/2 + p.title*.63, center + .31*r, .19*r, readable=True)
    stamp(art["crane"], -p.length/2 + p.title*.48, center - .20*r, .26*r)
    stamp(art["flags"], .250*p.length, center - .105*r, .34*r, readable=True)
    if p.registration:
        stamp(rgba(lettering(p.registration, True), WHITE), .250*p.length-.53*r,
              center - .105*r, .60*r, readable=True)
    if name == "A320neo":
        # The profile layout stores both sharklets above the nose.
        stamp(art["crane"], -19.08, 5.68, .47)
        panel[-32:, -60:] = 255
    return panel, (half, top, bottom)


def side_uv(xyz, bounds):
    half, top, bottom = bounds
    return np.stack((.5 + xyz[..., 2]/(2*half), (top-xyz[..., 1])/(top-bottom)), axis=-1)


def exterior(name, parts):
    if name == "A350-1000":
        # The entire airplane shares one atlas. Select the barrel, fin and
        # rudder by connected shell so paint never spills onto stabilizers.
        m = parts[0]
        keep = np.zeros(len(m["p"]), bool)
        for indices in shell_components(m):
            points = m["p"][indices]
            gear_cover = points[:, 2].max() < -33.4 and np.ptp(points[:, 0]) > 1.4
            if np.ptp(points[:, 2]) > 60 or points[:, 1].max() > 10 or gear_cover:
                keep[indices] = True
        return [dict(m, f=m["f"][keep[m["f"]].all(1)])]
    if name == "A320neo":
        return [m for m in parts if m["material"] in (68, 70, 72)]
    if name == "A350-900":
        fin = []
        for m in parts:
            if m["material"] in (23, 24, 25):
                use = abs(m["p"][m["f"], 0]).max(1) < .45
                fin.append(dict(m, f=m["f"][use], n=-m["n"]))
        return [parts[0], parts[4], *fin]
    return [m for m in parts if m["material"] in (10, 25, 27, 35, 51, 90)]


def bake_atlas(name, panels, bounds, shell, output):
    if name == "A320neo":
        atlas = np.concatenate((panels[0], panels[1][:, ::-1]))
        slots = range(66, 78)
    else:
        with ZipFile(RUNTIME / f"{name}.usdz") as archive:
            base = read_png(archive.read("0/texture-0.png"), 3)
        height, width = panels.shape[1:3]

        def paint(_, points, original, art):
            u, v = side_uv(points, bounds).T
            color = panels[(points[:, 0] > 0).astype(int), np.rint(v*(height-1)).astype(int),
                           np.rint(u*(width-1)).astype(int)].astype(float)
            # Preserve glazing, panel seams, handles and door placards.
            light = original.mean(1, keepdims=True)
            contrast = np.clip((light - 115) / 85, 0, 1)
            tint = color * np.clip(light / 255, .5, 1.05)
            return np.rint(original + contrast * (tint-original)).clip(0, 255).astype(np.uint8)

        islands = [dict(m, uv=m["uv"]*[1, -1]+[0, 1]) for m in shell]
        atlas = bake(0, base, islands, None, paint=paint)
        slots = (0,)
    png(output / "basecolor.png", atlas)
    return {f"M{i}": {"baseColor": "basecolor.png"} for i in slots}


def solid_paint(name, panels, bounds, shell, decals):
    # The solid models have no fuselage UVs. Reuse their exterior faces
    # for the artwork, excluding the separate windows, engines and wings.
    a350 = name == "A350-900"
    slots = (0, 4, 23, 24) if a350 else (10, 27, 56, *range(87, 97))
    recipe = {f"M{i}": {"baseColorLinearP3": linear_display_p3(NAVY)} for i in slots}
    # Cover connected panels edge to edge. Cropping at the logo would
    # leave visible seams between the source and decal paint finishes.
    atlas = np.concatenate(panels)
    group = []
    for m in shell:
        xyz, normals = m["p"][m["f"]], m["n"][m["f"]]
        x, y, z = xyz.mean(1).T
        use = abs(x) < 3.55
        if not a350:
            if m["material"] == 35:
                use &= (z < 22) | (abs(x) < .95)
            radial = np.column_stack((x, np.where(y>2.9, 0, y), np.zeros_like(z)))
            normals[(normals.mean(1)*radial).sum(1)<0] *= -1
        xyz, normals = xyz[use], normals[use]
        uv = side_uv(xyz, bounds)
        uv[..., 1] = (uv[..., 1] + (x[use, None] > 0)) / 2
        if len(xyz):
            group.append(decal_mesh(xyz, normals, uv.reshape(-1, 2), len(decals)))
    decals.append((np.dstack((atlas, np.full(atlas.shape[:2], 255, np.uint8))), group))
    return recipe


def belly(name, shell, parts, art, decals):
    p = PROFILES[name]
    r = p.radius
    # In a bottom view the 1 points towards the nose. Keep the world-space
    # projection independent of both side panels and of the UV seams.
    image = np.pad(art["hundred"], ((16, 16), (16, 16), (0, 0)))
    # The neo's low belly uses the white wing swatch. On the -1000
    # the wing box and gear doors have separate untextured materials.
    opaque = name in ("A320neo", "A350-1000")
    if name == "A350-1000":
        shell = shell + [parts[1], dict(parts[2], n=-parts[2]["n"])]
    if opaque:
        image = np.dstack((np.rint(NAVY + (image[..., :3].astype(float)-NAVY)*(image[..., 3:]/255)),
                           np.full(image.shape[:2], 255))).astype(np.uint8)

    def project(xyz):
        return np.stack((.5+(xyz[..., 2]+.025*p.length)/(3.1*r), .5-xyz[..., 0]/(1.48*r)), axis=-1)

    if opaque:
        # Keep projected UVs outside the mark intact. The USD sampler
        # clamps them to navy, including the long faces under the wings.
        group = []
        for mesh in shell:
            xyz, normals = mesh["p"][mesh["f"]], mesh["n"][mesh["f"]]
            x, y, z = xyz.mean(1).T
            if name == "A320neo":
                use = (y < -1.78) & (y > -2.55) & (abs(x) < 2.12) & (z > -16.3) & (z < 7)
            else:
                floor = -2.35 if mesh["material"] == 0 else -1.45
                use = (y < floor) & (abs(x) < 3.03) & (abs(z) < 8.15)
            if use.any():
                uv = project(xyz[use]).reshape(-1, 2)
                group.append(decal_mesh(xyz[use], normals[use], uv, len(decals)))
        decals.append((image, group))
        return

    def surface(mesh, xyz, normals):
        x, y, z = xyz.mean(1).T
        return (y < p.center-.45*r) & (abs(x) < r) & (abs(z) < p.length*.27)

    # Lift the belly logo clear of the separate side decals.
    shell = [dict(m, p=m["p"] - [0, .009, 0]) for m in shell]
    if not append_decal(decals, shell, image, project, surface):
        raise ValueError(f"{name}: no belly surfaces")


def paint(name, art):
    output = RUNTIME / "Liveries" / name / "lufthansa-100"
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="aerotrack-lh100-") as workdir:
        folder = Path(workdir)
        usd = folder / "base.usda"
        subprocess.run(["usdcat", str(RUNTIME / f"{name}.usdz"), "-o", str(usd)], check=True)
        parts = [m for _, m in meshes(usd.read_text())]
        shell = exterior(name, parts)
        left, bounds = side_panel(name, art, -1)
        right, _ = side_panel(name, art, 1)
        panels = np.stack((left, right))
        decals = []
        if name in ("A350-900", "B787-9"):
            recipe = solid_paint(name, panels, bounds, shell, decals)
        else:
            recipe = bake_atlas(name, panels, bounds, shell, output)
        belly(name, shell, parts, art, decals)
        write_decals(decals, folder, output)
        (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
        print(name, sum(len(m["f"]) for _, group in decals for m in group), "decal triangles", flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME")
    args = parser.parse_args()
    if unknown := set(args.airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {unknown}")
    art = artwork()
    for name in args.airframes or PROFILES:
        paint(name, art)
