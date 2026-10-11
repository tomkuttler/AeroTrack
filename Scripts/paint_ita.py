#!/usr/bin/env python3
"""Repaint AeroTrack's nine ITA Airways airframes from the supplied profiles."""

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
from paint_austrian import decal_coverage, decal_mesh, fin_mapping
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_profile_paint_uvs import (
    MARKER, PANEL_HEIGHT, WIDTH, horizontal_stabilizer_faces, meshes, plane,
)


REFERENCES = ROOT / "AssetSources/Airlines/ITA"
LIVERY = "ita-airways"
BLUE = np.array([24, 109, 178])
GREEN = np.array([0, 112, 78])
RED = np.array([201, 29, 35])
WHITE = np.array([244, 246, 243])
A350 = "A350-900"
PROFILE_SLOTS = {"A220-100": (1, 6), "A220-300": (1, 6), "A320neo": tuple(range(66, 78))}


@dataclass(frozen=True)
class Profile:
    # Profile pixel coordinates and the corresponding mesh crown/window heights.
    roof: int
    windows: int
    crown: float
    glazing: float
    width: float
    title: tuple[int, int, int, int]
    group: tuple[int, int, int, int]
    alliance: tuple[int, int, int, int]
    type_label: tuple
    slots: tuple[int, ...]
    # Nacelle exterior mesh, minimum span, and mark bounds (z0, y0, z1, y1).
    engine: tuple


PROFILES = {
    "A220-100": Profile(201, 246, 1.98, .86, 2.16, (215, 209, 338, 266),
                        (716, 211, 817, 230), (128, 234, 144, 251),
                        (705, 268, 766, 276), (5,), ("Part0", 5.71, -5.85, -2.42, -4.91, -1.58)),
    "A220-300": Profile(201, 246, 1.98, .86, 2.16, (215, 209, 338, 266),
                        (835, 211, 931, 230), (128, 234, 144, 251),
                        (795, 268, 879, 276), (5,), ("Part0", 5.71, -5.85, -2.42, -4.91, -1.58)),
    "A319-100": Profile(201, 252, 2.08, .65, 2.25, (223, 213, 369, 278),
                        (714, 220, 815, 240), (125, 239, 142, 254),
                        (), (0, 1), ("Part0", 6.10, -6.00, -2.31, -5.08, -1.48)),
    "A320-200": Profile(201, 253, 1.98, .72, 2.33, (223, 213, 369, 278),
                        (838, 220, 939, 240), (125, 239, 142, 254),
                        (), (0,), ("Part16", 6.16, -6.23, -2.32, -5.30, -1.48)),
    "A320neo": Profile(201, 253, 2.04, .67, 2.18, (223, 213, 369, 278),
                       (839, 220, 941, 240), (128, 239, 145, 254),
                       (820, 270, 879, 277), (), ("Part8", 6.58, -6.43, -2.53, -5.48, -1.62)),
    "A321neo": Profile(201, 253, 2.17, .71, 2.43, (223, 213, 369, 278),
                       (1046, 219, 1145, 239), (129, 239, 146, 254),
                       (1038, 269, 1094, 277), (0, 1, 5, 14, 15, 16, 17, 18, 22),
                       ("Part17", 7.25, -5.86, -2.45, -4.89, -1.52)),
    "A330-200": Profile(290, 365, 2.92, .78, 3.09, (259, 319, 450, 399),
                        (1370, 324, 1510, 349), (136, 348, 157, 367),
                        (), (0,), ("Part0", 10.08, -9.98, -3.10, -8.52, -1.84)),
    "A330-900neo": Profile(283, 350, 3.13, .86, 3.23, (259, 298, 455, 379),
                           (1548, 305, 1689, 333), (130, 329, 152, 349),
                           (1542, 368, 1620, 376), (2,), ("Part1", 10.44, -8.16, -3.32, -6.69, -1.97)),
    A350: Profile(290, 371, 4.79, 2.48, 3.24, (278, 310, 533, 412),
                  (1434, 324, 1616, 357), (129, 352, 156, 383),
                  (1447, 392, 1519, 400), (), ("Part14", 11.30, -8.80, -1.20, -7.11, .22)),
}


def crop(image, box):
    left, top, right, bottom = box
    return image[top:bottom, left:right]


def colored_artwork(image, *, engine=False):
    """Isolate the printed ink from the blue skin or white engine behind it."""
    red, green, blue, alpha = image.astype(float).transpose(2, 0, 1)
    vermilion = np.clip((np.minimum(red-green, red-blue)-20)/105, 0, 1)
    if engine:
        coverage = np.clip((green-red-8)/65, 0, 1)*np.clip((green-blue-3)/17, 0, 1)
        ink = GREEN
    else:
        # The white and silver ink is brighter and more neutral than the
        # surrounding blue. This keeps its antialiased edges.
        coverage = np.clip((red-118)/86, 0, 1) * np.clip((78-(blue-red))/53, 0, 1)
        ink = WHITE
    color = np.where((vermilion > coverage)[..., None], RED, ink)
    return np.dstack((color, np.rint(np.maximum(coverage, vermilion)*alpha))).astype(np.uint8)


def resize(image, width, height):
    source = subprocess.check_output([
        "magick", "-size", f"{image.shape[1]}x{image.shape[0]}", "-depth", "8", "rgba:-",
        "-resize", f"{width}x{height}!", "PNG32:-",
    ], input=image.tobytes())
    return read_png(source, 4)


class Paint:
    def __init__(self, airframe, profile, image, parts, artwork):
        self.airframe = airframe
        self.profile = profile
        self.image = image
        self.artwork = artwork
        points = np.concatenate([mesh["p"][mesh["f"].ravel()] for mesh in parts])
        self.nose, self.tail = (float(points[:, 2].min()), float(points[:, 2].max()))
        self.length = self.tail-self.nose
        self.fin_top = float(points[:, 1].max())
        self.width = np.flatnonzero((image[..., 3] > 128).any(0))[-1]+1
        self.pixels_per_meter = self.width/self.length
        self.height, _, self.trailing = fin_mapping(parts, profile.crown+.26, self.fin_top, self.length)
        # Fit the leading stripe edge and the red trailing edge in the clean
        # upper part of the supplied tail. Ignore the small fin fleet code.
        rows = np.arange(23, profile.roof-16)
        ref = image[rows, int(self.width*.78):].astype(int)
        r, g, b, a = ref.transpose(2, 0, 1)
        green = (g-r > 46) & (g-b > 7) & (a > 220)
        red = (r-g > 85) & (r-b > 75) & (a > 220)
        present = green.any(1) & red.any(1)
        green_start = np.argmax(green[present], axis=1)
        red_end = red.shape[1]-1-np.argmax(red[present, ::-1], axis=1)
        self.stripe_width = float(np.median(red_end-green_start))/self.pixels_per_meter
        self.ref_slope, self.ref_tip = np.polyfit(rows[present], red_end+int(self.width*.78), 1)

    def profile_xy(self, y, z):
        p = self.profile
        return (z-self.nose)*self.pixels_per_meter, p.windows+(p.glazing-y)*(p.windows-p.roof)/(p.crown-p.glazing)

    def tail_artwork(self, y, z, pattern_visibility=1):
        p = self.profile
        ref_x, sy = self.profile_xy(y, z)
        sy = np.where(y > p.crown, p.roof*(self.fin_top-y)/(self.fin_top-p.crown), sy)
        # Align the ribbon with the actual fin trailing edge and continue its
        # slope onto the aft fuselage below the crown.
        slope = -self.ref_slope*(p.windows-p.roof)/(p.crown-p.glazing)/self.pixels_per_meter
        trailing = np.interp(y, self.height, self.trailing)
        trailing += np.minimum(y-self.height[0], 0)*slope
        # Smooth the offset through the root where the actual fuselage replaces
        # the reference profile's fin silhouette.
        tail_x = self.ref_tip+self.ref_slope*sy+(z-trailing)*self.pixels_per_meter
        ref_x = np.where(y > p.crown, tail_x, ref_x)
        stripe = (z-trailing)/self.stripe_width
        # Stagger the geometric motifs in diagonal columns like the profile.
        spacing = (p.windows-p.roof)*.25
        columns = (ref_x-.33*sy-(self.width-p.roof*.91))/spacing
        rows = sy/(spacing*.83)
        column = np.floor(columns+.5)
        row = np.floor(rows+column*.43+.5)
        dx, dy = columns-column, rows+column*.43-row
        radial = np.hypot(dx, dy)
        motif = (column+2*row) % 4
        ring = np.clip((.068-abs(radial-.19))*21, 0, 1)
        diamond = np.clip((.058-abs(abs(dx)+abs(dy)-.22))*21, 0, 1)
        petals = ring*(.68+.32*np.cos(7*np.arctan2(dy, dx)))
        symbol = np.select([motif == 0, motif == 1, motif == 2], [ring, diamond, petals], default=ring*.65)
        # The pattern spans the fin and fades toward the forward edge on
        # the tailcone. Keep the tricolor and the extreme aft cone clear.
        band = np.clip((columns+17)/4, 0, 1)*np.clip((.1-columns)/2, 0, 1)
        pattern_alpha = (symbol*band*.38*pattern_visibility)[:, None]
        pattern = BLUE+np.array([150, 145, 112])
        red = np.clip((stripe+1/3)*self.stripe_width*115+.5, 0, 1)
        white = np.clip((stripe+2/3)*self.stripe_width*115+.5, 0, 1)
        green = np.clip((stripe+1)*self.stripe_width*115+.5, 0, 1)
        ribbon = (GREEN+(WHITE-GREEN)*white[:, None])*(1-red[:, None])+RED*red[:, None]
        # Behind the trailing edge the tailcone resumes its blue finish.
        end = np.clip(.5-(z-trailing)*115, 0, 1)
        end[y > self.height[0]] = 1
        visible = np.clip((sy-self.image.shape[0]*.76)/-13, 0, 1)
        ribbon_alpha = (green*end*visible)[:, None]
        alpha = ribbon_alpha+pattern_alpha*(1-ribbon_alpha)
        ink = np.divide(ribbon*ribbon_alpha+pattern*pattern_alpha*(1-ribbon_alpha), alpha,
                        out=np.broadcast_to(BLUE, ribbon.shape).astype(float).copy(), where=alpha>0)
        return ink, alpha

    def paint_tail(self, y, z):
        ink, alpha = self.tail_artwork(y, z)
        return BLUE+(ink-BLUE)*alpha

    def skin(self, positions, base):
        x, y, z = positions.T
        p = self.profile
        color = base[:, :3].astype(float)
        floor = {"A319-100": -2.65, "A321neo": -2.66, "A330-900neo": -3.55}.get(self.airframe, -3.9)
        painted = (abs(x) < p.width) & (y > floor)
        if self.airframe in PROFILE_SLOTS:
            # Winglets occupy a reserved UV panel above the nose. The A320neo
            # also maps excluded surfaces to a blank swatch at the atlas edge.
            painted &= (y <= p.crown+.08) | (z > self.length*.22)
            painted &= (z > self.nose-.2) & (z < self.tail+.2)
        rgb = color[painted]
        brightness = rgb.mean(1)
        opacity = np.clip((brightness-67)/102, 0, 1)
        shade = np.clip(brightness/235, .50, 1.07)
        paint = self.paint_tail(y[painted], z[painted])
        color[painted] = rgb+(paint*shade[:, None]-rgb)*opacity[:, None]
        return np.column_stack((np.rint(color).clip(0, 255).astype(np.uint8), base[:, 3:]))

    def body_artwork(self, side):
        # Rasterize only the markings, registering readable art independently
        # on both sides while keeping the same distance from the nose.
        p = self.profile
        title, group, alliance, _ = self.artwork
        marks = [(p.title, title), (p.group, group), (p.alliance, alliance)]
        if p.type_label:
            marks.append((p.type_label, colored_artwork(crop(self.image, p.type_label))))
        scale = 2
        left, top = min(box[0] for box, _ in marks)-3, min(box[1] for box, _ in marks)-3
        right, bottom = max(box[2] for box, _ in marks)+3, max(box[3] for box, _ in marks)+3
        panel = np.zeros(((bottom-top)*scale, (right-left)*scale, 4), dtype=np.uint8)
        for (x0, y0, x1, y1), image in marks:
            mark = resize(image, (x1-x0)*scale, (y1-y0)*scale)
            if side > 0:
                mark = mark[:, ::-1]
            panel[(y0-top)*scale:(y1-top)*scale, (x0-left)*scale:(x1-left)*scale] = mark
        return panel, (left, top, right, bottom)


def write_atlases(design, parts, text, archive, output):
    airframe, p = design.airframe, design.profile
    if airframe in PROFILE_SLOTS:
        if MARKER not in text:
            raise ValueError(f"{airframe} must have side-profile paint UVs")
        slots = {mesh["material"] for mesh in parts}
        if airframe == "A320neo":
            base = np.full((2*PANEL_HEIGHT, WIDTH, 3), 255, dtype=np.uint8)
        else:
            base = read_png(archive.read("0/texture-0.png"), 3)
        panels = []
        for index, side in enumerate((-1, 1)):
            original = base[index*PANEL_HEIGHT:(index+1)*PANEL_HEIGHT]
            painted = design.skin(plane(side), original.reshape(-1, 3))
            panels.append(painted.reshape(PANEL_HEIGHT, WIDTH, 3))
        png(output / "profile.png", np.concatenate(panels))
        recipe = {f"M{slot}": {"baseColor": "profile.png"} for slot in PROFILE_SLOTS[airframe] if slot in slots}
    else:
        recipe = {}

    materials = dict((int(slot), block) for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text))
    for slot in p.slots:
        path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', materials[slot])[1]
        base = read_png(archive.read(path), 4)
        if airframe == "A319-100":
            base = clean_a319_identifiers(base)
        selected = []
        for mesh in parts:
            if mesh["material"] != slot:
                continue
            if airframe == "A320-200" and mesh["name"] not in ("Part0", "Part10"):
                continue
            faces = mesh["f"]
            triangles = mesh["p"][faces]
            if np.ptp(mesh["p"][:, 0]) > 5:
                # Preserve the horizontal stabilizers, wing skins, and engines.
                body = abs(triangles[:, :, 0].mean(1)) < p.width
                if airframe in ("A319-100", "A321neo"):
                    body &= ~horizontal_stabilizer_faces(mesh)
                if airframe.startswith("A330"):
                    body &= abs(triangles[:, :, 0]).max(1) < p.width
                faces = faces[body]
            if len(faces):
                selected.append(dict(mesh, f=faces, uv=mesh["uv"]*[1, -1]+[0, 1]))
        painted = bake(slot, base, selected, None, paint=lambda _, points, pixels, __: design.skin(points, pixels))
        if not np.array_equal(painted, base):
            filename = f"paint-{slot}.png"
            png(output / filename, painted)
            recipe[f"M{slot}"] = {"baseColor": filename}
    return recipe


def projection(points, bounds):
    left, top, right, bottom = bounds
    return (points-[left, top])/[right-left, bottom-top]


def append_decal(decals, parts, image, project, select):
    integral = np.pad((image[..., 3] > 0).cumsum(0).cumsum(1), ((1, 0), (1, 0)))
    material = len(decals)
    result = []
    for mesh in parts:
        points, normals = mesh["p"][mesh["f"]], mesh["n"][mesh["f"]]
        chosen = select(mesh, points, normals)
        points, normals = points[chosen], normals[chosen]
        if not len(points):
            continue
        uv = project(points)
        visible = decal_coverage(uv.reshape(-1, 2), integral)
        if visible.any():
            result.append(decal_mesh(points[visible], normals[visible], uv[visible].reshape(-1, 2), material))
    if result:
        decals.append((image, result))
    return bool(result)


def exterior_normals(normals, side):
    # Some donor meshes reverse their face winding. The vertex normals still
    # identify the outward-facing fuselage and outer nacelle surfaces.
    return normals[:, :, 0].mean(1)*side > .32


def write_decals(design, parts, folder, output):
    airframe, p = design.airframe, design.profile
    decals = []
    body_slots = PROFILE_SLOTS.get(airframe, p.slots)
    if airframe == A350:
        body_slots = (0, 4)
    for side in (-1, 1):
        panel, bounds = design.body_artwork(side)

        def artwork_uv(points):
            x, y, z = points.transpose(2, 0, 1)
            u, v = design.profile_xy(y, z)
            return projection(np.stack((u, v), axis=-1), bounds)

        def body_surface(mesh, points, normals):
            x, y, z = points.mean(1).T
            allowed = mesh["material"] in body_slots
            if airframe.startswith("A220"):
                allowed = allowed or mesh["material"] == 5
            if airframe == "A320-200":
                allowed = mesh["name"] == "Part0"
            return allowed & (x*side > .68) & (abs(x) < p.width) & exterior_normals(normals, side)

        if not append_decal(decals, parts, panel, artwork_uv, body_surface):
            raise ValueError(f"{airframe}: no livery title faces on side {side}")

    _, _, _, nacelle = design.artwork
    engine_part, min_span, z0, y0, z1, y1 = p.engine

    def engine_uv(points):
        x, y, z = points.transpose(2, 0, 1)
        u = (z-z0)/(z1-z0)
        side = x.mean(1)[:, None] > 0
        return np.stack((np.where(side, 1-u, u), (y1-y)/(y1-y0)), axis=-1)

    def engine_surface(mesh, points, normals):
        x, y, z = points.mean(1).T
        return (mesh["name"] == engine_part) & (abs(x) > min_span) & exterior_normals(normals, np.sign(x))

    engine_mesh = next(mesh for mesh in parts if mesh["name"] == engine_part)
    if airframe == A350:
        # The outer nacelle has inward normals in this donor.
        engine_mesh = dict(engine_mesh, n=-engine_mesh["n"])
    if not append_decal(decals, [engine_mesh], nacelle, engine_uv, engine_surface):
        raise ValueError(f"{airframe}: no outer nacelle decal faces")

    if airframe == A350:
        # The A350's fin and fuselage use solid materials. Project the tail
        # artwork onto their surface while keeping the separate glazing.
        bounds = (15., -2.1, design.tail+.5, design.fin_top+.2)
        left, bottom, right, top = bounds
        zz, yy = np.meshgrid(np.linspace(left, right, 1250), np.linspace(top, bottom, 960))
        def tail_uv(points):
            x, y, z = points.transpose(2, 0, 1)
            return projection(np.stack((z, -y), axis=-1), (left, -top, right, -bottom))

        def tail_image(fin):
            y = yy.ravel()
            # Fade the side motifs near the crown, where the cylindrical
            # surface turns away from the source profile.
            visibility = 1 if fin else .58*np.clip((p.crown-.50-y)/1.6, 0, 1)
            rgb, alpha = design.tail_artwork(y, zz.ravel(), visibility)
            if fin:
                rgb = BLUE+(rgb-BLUE)*alpha
                alpha[:] = 1
            return np.rint(np.column_stack((rgb, 255*alpha))).clip(0, 255).astype(np.uint8).reshape(*yy.shape, 4)

        def fin_surface(mesh, points, normals):
            x, y, z = points.mean(1).T
            return (abs(x) < .9) & (y > 3.25) & (z > 20.4)

        def tail_surface(mesh, points, normals):
            x, _, z = points.mean(1).T
            return (abs(x) < p.width) & (z > 14.5)

        # The multilayer fin's stored normals face into the model.
        fin_parts = [dict(mesh, n=-mesh["n"]) for mesh in parts if mesh["material"] in (23, 24, 25)]
        tail_parts = [mesh for mesh in parts if mesh["material"] in body_slots]
        if not append_decal(decals, fin_parts, tail_image(True), tail_uv, fin_surface):
            raise ValueError(f"{airframe}: no fin decal faces")
        if not append_decal(decals, tail_parts, tail_image(False), tail_uv, tail_surface):
            raise ValueError(f"{airframe}: no tail decal faces")

    solid_parts = []
    if airframe == "A320neo":
        # The shared profile UVs send the center belly to the same white
        # swatch as the wings. Paint just these surfaces in the livery USDZ.
        for mesh in parts:
            if mesh["name"] not in ("Part8", "Part21", "Part22"):
                continue
            points = mesh["p"][mesh["f"]]
            _, y, z = points.mean(1).T
            use = (abs(points[:, :, 0]).max(1) < 2.13) & (y < -2.01) & (y > -2.55)
            use &= (z > -16.3) & (z < 7.0)
            if mesh["uv"] is not None:
                use &= np.isclose(mesh["uv"][mesh["f"]], .01).all(axis=(1, 2))
            if use.any():
                normals = mesh["n"][mesh["f"]][use]
                solid_parts.append(decal_mesh(points[use], normals, np.zeros((use.sum()*3, 2)), len(decals)))

    textures = {}
    for index, (image, _) in enumerate(decals):
        texture = folder / f"artwork-{index}.png"
        png(texture, image)
        textures[index] = texture.read_bytes()
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
            baseColorTexture={"index": index}, metallicFactor=0, roughnessFactor=.46)) for index in textures],
        textures=[dict(source=index, sampler=0) for index in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    decal_parts = [mesh for _, group in decals for mesh in group]
    if solid_parts:
        source.doc["materials"].append(dict(pbrMetallicRoughness=dict(
            baseColorFactor=[*linear_srgb(BLUE), 1], metallicFactor=0, roughnessFactor=.46)))
        decal_parts.extend(solid_parts)
    package = folder / "decals.usdz"
    write_package(source, decal_parts, package, texture_overrides=textures)
    shutil.copyfile(package, output / package.name)
    return sum(len(mesh["f"]) for mesh in decal_parts)


def linear_srgb(rgb):
    rgb = np.asarray(rgb)/255
    return np.where(rgb <= .04045, rgb/12.92, ((rgb+.055)/1.055)**2.4)


def linear_display_p3(rgb):
    return (np.array([[.822593, .177534, 0], [.033200, .966784, 0], [.017085, .072396, .910302]])
            @ linear_srgb(rgb)).tolist()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint all nine airframes")
    args = parser.parse_args()
    if unknown := set(args.airframes)-PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    donor = read_png((REFERENCES / f"{A350}.png").read_bytes(), 4)
    neo = read_png((REFERENCES / "A321neo.png").read_bytes(), 4)
    artwork = (
        colored_artwork(crop(donor, PROFILES[A350].title)),
        colored_artwork(crop(donor, PROFILES[A350].group)),
        colored_artwork(crop(donor, PROFILES[A350].alliance)),
        colored_artwork(crop(neo, (541, 322, 592, 367)), engine=True),
    )
    for airframe in args.airframes or PROFILES:
        with tempfile.TemporaryDirectory(prefix="aerotrack-ita-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            usd = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            image = read_png((REFERENCES / f"{airframe}.png").read_bytes(), 4)
            design = Paint(airframe, PROFILES[airframe], image, parts, artwork)
            output = RUNTIME / "Liveries" / airframe / LIVERY
            output.mkdir(parents=True, exist_ok=True)
            with zipfile.ZipFile(package) as archive:
                recipe = write_atlases(design, parts, text, archive, output)
            if airframe == A350:
                recipe = {f"M{slot}": dict(baseColorLinearP3=linear_display_p3(BLUE), metalness=0, roughness=.46)
                          for slot in (0, 4, 23)}
            if not recipe:
                raise ValueError(f"{airframe}: no paint overrides")
            triangles = write_decals(design, parts, folder, output)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2)+"\n")
            print(f"{airframe}: {len(recipe)} paint overrides and {triangles:,} decal triangles", flush=True)


if __name__ == "__main__":
    main()
