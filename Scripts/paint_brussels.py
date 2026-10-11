#!/usr/bin/env python3
"""Bake the supplied Brussels Airlines profiles into AeroTrack's White airframes."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from types import SimpleNamespace

import numpy as np

from paint_a320 import png, read_png
from paint_austrian import decal_coverage, decal_mesh
from paint_eurowings import baked_textures
from paint_lufthansa_city import lettering
from paint_swiss import ALLIANCE
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_profile_paint_uvs import meshes


REFERENCES = ROOT / "AssetSources/Airlines/Brussels"
NAVY = (23, 31, 78)
BLUE = (1, 60, 118)
SKY = (122, 150, 193)
SILVER = (186, 195, 199)
PALE = (205, 212, 215)
LIGHT = (222, 227, 230)
RED = (226, 34, 29)
RED_LIGHT = (233, 68, 57)
RED_DARK = (214, 18, 28)
GROUP = (101, 117, 126)


@dataclass(frozen=True)
class Profile:
    # Aircraft bounds and the positions of the crown and windows on the mesh.
    length: float
    crown: float
    windows: float
    fin_height: float
    slots: tuple[int, ...]
    # Pixel coordinates in the trimmed side profile.
    roof: int
    glazing: int
    title: tuple[int, int, int, int]
    subtitle: tuple[int, int, int, int]
    alliance: int
    group: tuple[int, int]
    flags: tuple[int, int]
    fin_offset: int
    # Winglet mesh and minimum span, center (z, y), and dot spacing in meters.
    winglet: tuple[str, float, float, float, float]
    reference: str = ""


PROFILES = {
    "A319-100": Profile(33.84, 2.08, .65, 8.06, (0, 1), 201, 250,
                        (207, 210, 467, 261), (207, 268, 311, 283), 139, (713, 221),
                        (899, 240), -8, ("Part0", 16.48, 4.11, .55, .123), reference="A319"),
    "A320-200": Profile(37.57, 1.98, .72, 8.01, (0,), 201, 250,
                        (245, 210, 505, 261), (245, 268, 349, 283), 139, (839, 221),
                        (1025, 241), -2, ("Part27", 16.95, 3.08, .49, .103), reference="A320"),
    "A320neo": Profile(37.57, 2.04, .67, 7.92, tuple(range(66, 78)), 201, 250,
                       (245, 210, 505, 261), (245, 268, 349, 283), 139, (857, 221),
                       (1025, 241), -8, ("Part8", 17.10, 3.82, 1.55, .147)),
    "A330-300": Profile(63.66, 2.92, .78, 11.31, (0,), 283, 350,
                        (381, 299, 795, 369), (381, 382, 547, 405), 162, (1517, 310),
                        (1761, 344), -4, ("Part0", 28.60, 9.16, 2.36, .183)),
}


def body_dots(airframe):
    # Centers and elliptical radii traced from the side profiles. The rear
    # pattern on the shorter A319-100 moves forward as the cabin gets shorter.
    if airframe == "A330-300":
        return [
            (140, 330, 10, 7, LIGHT), (202, 326, 9, 7, LIGHT), (259, 320, 12, 10, PALE),
            (198, 372, 10, 10, PALE), (259, 372, 15, 15, SILVER), (325, 372, 12, 12, SKY),
            (259, 433, 13, 12, SKY), (325, 432, 22, 20, BLUE), (393, 432, 17, 15, NAVY),
            (1370, 432, 15, 14, NAVY), (1437, 432, 18, 17, BLUE), (1503, 433, 22, 20, SKY),
            (1567, 432, 15, 14, SILVER), (1629, 430, 11, 9, SILVER),
            (1437, 373, 11, 11, SKY), (1503, 373, 12, 12, SILVER), (1567, 374, 11, 11, PALE),
            (1503, 318, 11, 9, LIGHT), (1791, 318, 11, 9, LIGHT), (1856, 318, 13, 12, LIGHT),
            (1923, 318, 15, 13, LIGHT), (1857, 373, 11, 10, PALE), (1925, 372, 16, 13, SILVER),
            (1990, 354, 11, 10, PALE), (1990, 278, 16, 17, PALE),
            (1791, 278, 12, 12, LIGHT), (1856, 278, 12, 12, PALE), (1923, 278, 14, 15, PALE),
        ]
    short = airframe == "A319-100"
    rear = -72 if short else 0
    tail = -127 if short else 0
    dots = [
        (120, 230, 8.5, 7, LIGHT), (171, 229, 8.5, 8, LIGHT),
        (120, 265, 8.5, 8.5, PALE), (171, 265, 12, 12, SILVER),
        (171, 302, 8.5, 8, SKY), (222, 302, 15, 14, BLUE), (274, 303, 11.5, 11, NAVY),
        (768+rear, 302, 11.5 if short else 17, 11 if short else 15, NAVY),
        (819+rear, 302, 13.5, 12.5, BLUE),
        (870+rear, 302, 17 if short else 11.5, 15 if short else 10.5, SKY if short else (84, 109, 159)),
        (923+rear, 302, 11.5, 10.5, SILVER), (975+rear, 301, 8, 7.5, SILVER),
        (819+rear, 265, 8.5, 8.5, SKY), (870+rear, 265, 9.5, 9.5, SILVER),
        (923+rear, 265, 8.5, 8.5, PALE), (1056+tail, 229, 8, 7.5, LIGHT),
        (1107+tail, 228, 10, 10, LIGHT), (1159+tail, 230, 12, 10.5, LIGHT),
        (1107+tail, 264, 8.5, 8.5, PALE), (1159+tail, 263, 12.5, 12, SILVER),
        (1056+tail, 202, 9.5, 9, PALE), (1107+tail, 202, 10.5, 10.5, PALE),
        (1159+tail, 202, 12.5, 12.5, PALE),
    ]
    if not short:
        dots.append((223, 265, 8.5, 8.5, SKY))
    return dots


def fin_dots(airframe):
    if airframe == "A330-300":
        return [
            (2057, 10, 15, 14, LIGHT), (2125, 9, 19, 19, PALE),
            (1990, 75, 15, 15, RED_LIGHT), (2057, 75, 19, 19, RED), (2125, 76, 18, 18, PALE),
            (1923, 142, 18, 18, RED), (1990, 142, 24, 24, RED_LIGHT), (2057, 142, 21, 21, RED_DARK),
            (1856, 210, 15, 15, LIGHT), (1923, 210, 12.5, 12.5, RED_LIGHT),
            (1990, 210, 21, 21, RED), (2057, 210, 12.5, 12.5, RED_DARK),
        ]
    shift = -127 if airframe == "A319-100" else 0
    return [(x+shift, y, radius, radius, color) for x, y, radius, color in (
        (1211, 0, 13, PALE), (1159, 52, 10.5, RED_LIGHT), (1211, 52, 14.5, RED_DARK),
        (1107, 104, 14, RED), (1159, 104, 18.5, RED_LIGHT), (1211, 104, 16, RED_DARK),
        (1056, 156, 10, LIGHT), (1107, 156, 10, RED_LIGHT),
        (1159, 156, 16, RED), (1211, 156, 10, RED_DARK),
        (1004, 203, 8, LIGHT),
    )]


def ink_mask(image):
    r, g, b, alpha = image.astype(float).transpose(2, 0, 1)
    # Strong blue-minus-green separates the dark ink from the window glass.
    navy = np.minimum((b-g-np.maximum(0, g-r)*.65-13)/24, (155-r)/85)
    return np.rint(np.clip(navy, 0, 1)*alpha).astype(np.uint8)


def resize_mask(mask, size):
    data = subprocess.check_output(["magick", "-size", f"{mask.shape[1]}x{mask.shape[0]}",
                                    "-depth", "8", "gray:-", "-resize", size, "PNG24:-"], input=mask.tobytes())
    return read_png(data, 3)[:, :, 0]


def wordmarks(images):
    masks = []
    for airframe in ("A319-100", "A320-200", "A330-300"):
        left, top, right, bottom = PROFILES[airframe].title
        masks.append(resize_mask(ink_mask(images[airframe][top:bottom, left:right]), "780x150!"))
    # The different door and window positions expose different parts of the
    # same logo. Close only the small gaps where each reference has glazing.
    title = np.maximum.reduce(masks)
    data = subprocess.check_output(["magick", "-size", "780x150", "-depth", "8", "gray:-",
                                    "-morphology", "Close", "Disk:5", "PNG24:-"], input=title.tobytes())
    left, top, right, bottom = PROFILES["A330-300"].subtitle
    subtitle = ink_mask(images["A330-300"][top:bottom, left:right])
    return read_png(data, 3)[:, :, 0], subtitle


def flag_images():
    belgian = np.empty((36, 54, 3), dtype=np.uint8)
    for index, color in enumerate(((18, 18, 20), (250, 224, 66), (224, 33, 42))):
        belgian[:, index*18:(index+1)*18] = color
    european = np.full((36, 54, 3), (26, 43, 112), dtype=np.uint8)
    y, x = np.ogrid[:36, :54]
    for angle in np.arange(12)*np.pi/6:
        star = (x-26.5-11*np.cos(angle))**2+(y-17.5-11*np.sin(angle))**2 < 1.4**2
        european[star] = (249, 206, 43)
    return belgian, european


def paint_dots(color, x, y, dots, opacity=1):
    for cx, cy, rx, ry, ink in dots:
        indices = np.flatnonzero((abs(x-cx)<rx+1) & (abs(y-cy)<ry+1))
        distance = np.hypot((x[indices]-cx)/rx, (y[indices]-cy)/ry)
        alpha = np.clip((1-distance)*min(rx, ry)+.5, 0, 1)
        color[indices] += (ink-color[indices]) * (alpha*np.broadcast_to(opacity, x.shape)[indices])[:, None]


def winglet_dots():
    return [(42+18*i, 42+18*j, r, r, RED) for i, j, r in (
        (-1, -1, 3.2), (0, -1, 4), (1, -1, 4.7), (-1, 0, 4.5), (0, 0, 6.5),
        (1, 0, 5.6), (-1, 1, 3.2), (0, 1, 4.7), (1, 1, 3.4),
    )]


class Paint:
    def __init__(self, airframe, width, artwork):
        self.airframe = airframe
        self.profile = p = PROFILES[airframe]
        self.width = width
        self.dots = body_dots(airframe) + fin_dots(airframe)
        self.tips = winglet_dots()
        title, subtitle, alliance, member, group, belgian, european = artwork
        gx, gy = p.group
        fx, fy = p.flags
        scale = 1.3 if airframe == "A330-300" else 1.
        self.marks = [
            (title, p.title, NAVY), (subtitle, p.subtitle, NAVY),
            (alliance, (p.alliance-8*scale, p.glazing-12*scale, p.alliance+8*scale, p.glazing+4*scale), GROUP),
        ]
        self.group_decal = None
        if airframe == "A330-300":
            # The A330's 1K shared atlas has too few texels at this spot for
            # the small lettering. Give both lines a dedicated texture.
            self.group_decal = [
                (member, (gx, gy, gx+43, gy+7)),
                (group, (gx, gy+12, gx+136, gy+22)),
            ]
        else:
            self.marks.extend([
                (member, (gx, gy, gx+37, gy+7), GROUP),
                (group, (gx, gy+9, gx+102, gy+17), GROUP),
            ])
        self.marks.extend([
            (belgian, (fx, fy, fx+16, fy+11), None),
            (european, (fx+21, fy, fx+37, fy+11), None),
        ])

    def __call__(self, slot, positions, base, _):
        p = self.profile
        x, y, z = positions.T
        color = base[:, :3].astype(float)
        # Paint follows the side relief while windows and panel grooves retain
        # the surface detail carried in the original color atlas.
        opacity = np.clip((color.mean(1)-100)/106, 0, 1)
        ref_x = (z/p.length + .5)*self.width
        ref_y = p.glazing + (p.windows-y)*(p.glazing-p.roof)/(p.crown-p.windows)

        # The profile baker supplies synthetic lateral positions for the neo.
        fin_width = 2.0 if self.airframe == "A320neo" else 1.3
        fin = (y>p.crown) & (z>p.length*.27) & (abs(x)<fin_width)
        ref_y[fin] = p.roof*(p.fin_height-y[fin])/(p.fin_height-p.crown)
        ref_x[fin] += p.fin_offset*np.clip((y[fin]-p.crown)*1.5, 0, 1)
        body_width = 3.09 if self.airframe == "A330-300" else 2.27
        body = (abs(x)>.48) & (abs(x)<body_width) & (y<=p.crown+.02)
        painted = fin | body
        # The same atlas also covers a few fairings. Limit the projection
        # to the cylindrical body and the fin.
        body_color = color[painted]
        paint_dots(body_color, ref_x[painted], ref_y[painted], self.dots, opacity[painted])
        color[painted] = body_color

        for image, (left, top, right, bottom), ink in self.marks:
            use = np.flatnonzero(body & (ref_x>=left) & (ref_x<=right) & (ref_y>=top) & (ref_y<=bottom))
            u = (ref_x[use]-left)/(right-left)
            u = np.where(x[use]<0, u, 1-u)
            v = (ref_y[use]-top)/(bottom-top)
            if ink is None:
                ink = image[np.rint(v*(image.shape[0]-1)).astype(int), np.rint(u*(image.shape[1]-1)).astype(int)]
                alpha = 1
            else:
                alpha = sample(image, u, v).ravel()
            color[use] += (ink-color[use])*(opacity[use]*alpha)[:, None]

        if self.airframe == "A320neo":
            # Reuse the virtual panels above the nose in the shared profile UVs.
            _, _, cz, cy, spacing = p.winglet
            tip_z, tip_y = z+19.4+3.7, y-5.55+1.6
            tip = (abs(tip_z-cz)<spacing*2.4) & (abs(tip_y-cy)<spacing*2.4)
            tip_color = color[tip]
            paint_dots(tip_color, 42+(tip_z[tip]-cz)*18/spacing, 42-(tip_y[tip]-cy)*18/spacing, self.tips)
            color[tip] = tip_color

        return np.column_stack((np.rint(color).clip(0, 255).astype(np.uint8), base[:, 3:]))


def winglet_decal(parts, design):
    name, cutoff, z, y, spacing = design.profile.winglet
    part = next(mesh for mesh in parts if mesh["name"] == name)
    coordinates = part["p"][part["f"]]
    normals = part["n"][part["f"]]
    # Only the upright faces can receive the mark. The upper and lower wing
    # skins share the donor paint atlas with other geometry.
    face_normals = normals.mean(1)
    select = (abs(coordinates[:, :, 0].mean(1))>cutoff) & (abs(face_normals[:, 0])>.5)
    coordinates, normals = coordinates[select], normals[select]
    uv = np.column_stack((.5+(coordinates[:, :, 2].ravel()-z)/spacing*18/84,
                          .5-(coordinates[:, :, 1].ravel()-y)/spacing*18/84))
    yy, xx = np.indices((85, 85))
    coverage = np.zeros((xx.size, 1))
    for cx, cy, rx, ry, _ in design.tips:
        distance = np.hypot((xx.ravel()-cx)/rx, (yy.ravel()-cy)/ry)
        coverage[:, 0] = np.maximum(coverage[:, 0], np.clip((1-distance)*rx+.5, 0, 1))
    alpha = np.rint(coverage.reshape(xx.shape)*255).astype(np.uint8)
    integral = np.pad((alpha>0).cumsum(0).cumsum(1), ((1, 0), (1, 0)))
    visible = decal_coverage(uv, integral)
    if not visible.any():
        raise ValueError(f"No winglet decal faces found: {design.airframe}")
    mesh = decal_mesh(coordinates[visible], normals[visible], uv.reshape(-1, 3, 2)[visible].reshape(-1, 2), 0)
    rgba = np.empty((*xx.shape, 4), dtype=np.uint8)
    rgba[:, :, :3] = RED
    rgba[:, :, 3] = alpha
    return mesh, rgba


def a330_group_decal(parts, design):
    gx, gy = design.profile.group
    left, top, right, bottom = gx-3, gy-3, gx+139, gy+25
    scale = 6
    alpha = np.zeros(((bottom-top)*scale, (right-left)*scale), dtype=np.uint8)
    for mask, (x0, y0, x1, y1) in design.group_decal:
        alpha[(y0-top)*scale:(y1-top)*scale, (x0-left)*scale:(x1-left)*scale] = resize_mask(
            mask, f"{(x1-x0)*scale}x{(y1-y0)*scale}!",
        )
    rgba = np.empty((*alpha.shape, 4), dtype=np.uint8)
    rgba[:, :, :3] = GROUP
    rgba[:, :, 3] = alpha

    body = next(mesh for mesh in parts if mesh["name"] == "Part0")
    points = body["p"][body["f"]]
    normals = body["n"][body["f"]]
    x, y, z = points.transpose(2, 0, 1)
    side = x.mean(1)
    p = design.profile
    ref_x = (z/p.length + .5)*design.width
    ref_y = p.glazing + (p.windows-y)*(p.glazing-p.roof)/(p.crown-p.windows)
    u = (ref_x-left)/(right-left)
    # Reverse the starboard projection so the text reads left to right on both sides.
    u = np.where(side[:, None] < 0, u, 1-u)
    uv = np.column_stack((u.ravel(), ((ref_y-top)/(bottom-top)).ravel()))
    integral = np.pad((alpha>0).cumsum(0).cumsum(1), ((1, 0), (1, 0)))
    selected = (abs(side)>.65) & (abs(side)<3.09) & decal_coverage(uv, integral)
    if not (np.any(side[selected] < 0) and np.any(side[selected] > 0)):
        raise ValueError("The A330 group decal must cover both sides of the fuselage")
    mesh = decal_mesh(points[selected], normals[selected], uv.reshape(-1, 3, 2)[selected].reshape(-1, 2), 1)
    return mesh, rgba


def write_decals(parts, design, output, scratch):
    decals = [winglet_decal(parts, design)]
    if design.group_decal is not None:
        decals.append(a330_group_decal(parts, design))
    textures = {}
    for index, (_, rgba) in enumerate(decals):
        texture = scratch / f"decal-{index}.png"
        png(texture, rgba)
        textures[index] = texture.read_bytes()
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
            baseColorTexture={"index": index}, metallicFactor=0, roughnessFactor=.53)) for index in textures],
        textures=[dict(source=index, sampler=0) for index in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    package = scratch / "decals.usdz"
    write_package(source, [mesh for mesh, _ in decals], package, texture_overrides=textures)
    shutil.copyfile(package, output / package.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint all four airframes")
    args = parser.parse_args()
    if unknown := set(args.airframes)-PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    images = {airframe: read_png(subprocess.check_output(
        ["magick", str(REFERENCES / f"{profile.reference or airframe}.png"), "-trim", "+repage", "PNG32:-"]), 4)
        for airframe, profile in PROFILES.items()}
    artwork = (*wordmarks(images), read_png(ALLIANCE.read_bytes(), 4)[:, :, 3],
               lettering("Member of"), lettering("LUFTHANSA GROUP", True), *flag_images())
    with tempfile.TemporaryDirectory(prefix="aerotrack-brussels-") as temporary:
        scratch = Path(temporary)
        for airframe in args.airframes or PROFILES:
            output = RUNTIME / "Liveries" / airframe / "brussels-airlines"
            output.mkdir(parents=True, exist_ok=True)
            design = Paint(airframe, images[airframe].shape[1], artwork)
            package = RUNTIME / f"{airframe}.usdz"
            recipe = baked_textures(airframe, design.profile, package, scratch, design, output)
            if not recipe:
                raise ValueError(f"No paint surfaces found: {airframe}")
            if airframe != "A320neo":
                parts = [mesh for _, mesh in meshes((scratch / f"{airframe}.usda").read_text())]
                write_decals(parts, design, output, scratch)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            print(f"{airframe}: {len(recipe)} material overrides", flush=True)


if __name__ == "__main__":
    main()
