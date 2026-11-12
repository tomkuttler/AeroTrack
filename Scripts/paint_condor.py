#!/usr/bin/env python3
"""Reproduce the five supplied Condor stripe schemes on AeroTrack's Airbus models."""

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
from paint_austrian import decal_mesh
from paint_discover import rgba
from paint_ita import append_decal, resize
from paint_lufthansa_city import lettering
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_profile_paint_uvs import BOTTOM, HALF_LENGTH, MARKER, TOP, horizontal_stabilizer_faces, meshes


LOGO = ROOT / "Scripts/Artwork/condor/condor.svg"
INK = (17, 18, 19)
WIDEBODY = "A330-900neo"
PROFILE_ATLAS = "A320neo"
SHARED_UV_SLOTS = {"A321": (12, 14, 16), "A321neo": (17,)}
# The earlier models use short tip fences, while the newer aircraft have taller winglets.
WINGLET_MARKS = {
    "A320-200": (16.88, 3.14, .61, .28),
    "A320neo": (17.43, 4.12, 1.65, .58),
    "A321": (18.12, 4.44, .44, .26),
    "A321neo": (18.60, 4.52, 1.45, .55),
    WIDEBODY: (30.50, 11.57, 2.35, .54),
}


@dataclass(frozen=True)
class Profile:
    rgb: tuple[int, int, int]
    nose_band: float
    tail_band: float
    intermediate_bands: int
    body_width: float
    crown: float
    title_distance: float
    title_width: float
    body_slots: tuple[int, ...]
    # Mesh name, outer surface span, and the badge center and width.
    engine: tuple[str, float, float, float, float]
    tail_flag: bool = False


PROFILES = {
    "A320-200": Profile((252, 173, 57), 2.00, 2.14, 21, 2.34, 1.98, 8.55, 4.55,
                        (0,), ("Part16", 6.14, -5.77, -1.99, .78)),
    "A320neo": Profile((224, 29, 52), 1.88, 2.05, 21, 2.23, 2.04, 8.62, 4.62,
                       tuple(range(66, 78)), ("Part8", 6.58, -5.95, -2.02, .76), True),
    "A321": Profile((36, 149, 224), 2.58, 1.42, 25, 2.42, 2.22, 10.42, 4.89,
                    (0, 1, 2, 3, 12, 13, 14, 15, 16), ("Part15", 6.90, -5.44, -2.03, .79)),
    "A321neo": Profile((0, 134, 101), 1.52, 2.10, 25, 2.43, 2.18, 8.60, 4.86,
                       (0, 1, 5, 14, 15, 16, 17, 18, 22), ("Part17", 7.25, -5.38, -2.00, .79), True),
    WIDEBODY: Profile((193, 163, 112), 2.34, 2.50, 29, 3.25, 3.13, 12.60, 7.22,
                      (2,), ("Part1", 10.44, -7.43, -2.54, 1.27)),
}


class Paint:
    def __init__(self, airframe, parts):
        self.airframe = airframe
        self.profile = p = PROFILES[airframe]
        points = np.concatenate([mesh["p"][mesh["f"].ravel()] for mesh in parts])
        self.nose, self.tail = float(points[:, 2].min()), float(points[:, 2].max())
        self.fin_top = float(points[:, 1].max())
        inner = np.linspace(self.nose + p.nose_band, self.tail - p.tail_band, p.intermediate_bands + 1)
        self.edges = np.r_[self.nose - 2, inner, self.tail + 2]
        self.tail_badge = (inner[-1] + inner[-2]) / 2

    def stripe(self, z):
        band = np.searchsorted(self.edges, z, side="right").clip(1, len(self.edges) - 1)
        distance = np.minimum(z - self.edges[band - 1], self.edges[band] - z)
        return np.clip(.5 + np.where(band % 2, distance, -distance) * 55, 0, 1)

    def tint(self, z, base):
        color = base[:, :3].astype(float)
        # Preserve the white model's dark glazing, seams, stencils and shading.
        brightness = color.mean(1)
        paintable = np.clip((brightness - 95) / 118, 0, 1)
        shade = np.clip(brightness / 238, .62, 1)
        coverage = self.stripe(z) * paintable
        weight = shade * coverage
        color += self.profile.rgb * weight[:, None] - color * coverage[:, None]
        # The fifth channel tracks how much of the palette color each pixel
        # receives, including the antialiased edge and existing shading.
        return np.column_stack((color.round(), base[:, 3], (weight * 255).round())).astype(np.uint8)


def save_stripe_texture(output, name, pixels):
    texture = f"{name}.png"
    mask = f"{name}-mask.png"
    png(output / texture, pixels[..., :4])
    png(output / mask, np.repeat(pixels[..., 4:5], 3, axis=2))
    return {"baseColor": texture, "stripeMask": mask}


def exterior(paint, parts):
    p = paint.profile
    selected = []
    for mesh in parts:
        if mesh["material"] not in p.body_slots:
            continue
        if paint.airframe == "A320-200" and mesh["name"] not in ("Part0", "Part10"):
            continue
        points = mesh["p"][mesh["f"]]
        centers = points.mean(1)
        body = (abs(centers[:, 0]) < p.body_width) & (centers[:, 1] > (-3.50 if paint.airframe == WIDEBODY else -2.66))
        if np.ptp(mesh["p"][:, 0]) > 5:
            if paint.airframe == WIDEBODY:
                body &= abs(points[:, :, 0]).max(1) < p.body_width
            else:
                body &= ~horizontal_stabilizer_faces(mesh)
        if body.any():
            selected.append(dict(mesh, f=mesh["f"][body]))
    return selected


def paint_profile_atlas(paint, parts, output):
    if not any(mesh["material"] == 68 for mesh in parts):
        raise ValueError("A320neo requires its side-profile UV layout")
    z = np.linspace(-HALF_LENGTH, HALF_LENGTH, 2048)
    y = np.linspace(TOP, BOTTOM, 640)
    opacity = paint.stripe(z)[None, :] * ((y[:, None] <= paint.profile.crown + .08) | (z > 7.0))
    panel = np.full((*opacity.shape, 5), 255, dtype=np.uint8)
    panel[..., :3] = np.rint(255 + (np.array(paint.profile.rgb) - 255) * opacity[:, :, None])
    panel[..., 4] = np.rint(opacity * 255)
    atlas = np.concatenate([panel, panel[:, ::-1]])
    # The wings and stabilizers use a shared blank swatch near the atlas corner.
    atlas[-22:-6, 12:28] = (255, 255, 255, 255, 0)
    recipe = save_stripe_texture(output, "stripes", atlas)
    return {f"M{slot}": recipe for slot in paint.profile.body_slots}


def clip_at_z(polygon, edge, direction):
    distance = (polygon[:, 2] - edge) * direction
    result = []
    for index in range(len(polygon)):
        previous = index - 1
        if (distance[previous] >= 0) != (distance[index] >= 0):
            ratio = distance[previous] / (distance[previous] - distance[index])
            result.append(polygon[previous] + ratio * (polygon[index] - polygon[previous]))
        if distance[index] >= 0:
            result.append(polygon[index])
    return np.asarray(result)


def band_mesh(mesh, paint, material):
    # Keep the original atlas coordinates, but split only the exterior faces
    # at paint boundaries. Shared UVs elsewhere stay on the white model.
    vertices = np.column_stack((mesh["p"], mesh["n"], mesh["uv"]))[mesh["f"]]
    low, high = vertices[:, :, 2].min(1), vertices[:, :, 2].max(1)
    bands = []
    for lo, hi in zip(paint.edges[::2], paint.edges[1::2]):
        inside = (low >= lo) & (high <= hi)
        if inside.any():
            bands.append(vertices[inside])
        cross = ~inside & (low < hi) & (high > lo)
        for polygon in vertices[cross]:
            clipped = clip_at_z(polygon, lo, 1)
            clipped = clip_at_z(clipped, hi, -1)
            if len(clipped) >= 3:
                indices = [[0, vertex, vertex + 1] for vertex in range(1, len(clipped) - 1)]
                bands.append(clipped[indices])
    triangles = np.concatenate(bands)
    normals = triangles[..., 3:6]
    uv = triangles[..., 6:].reshape(-1, 2)
    # Keep these surfaces under the markings that project onto the same skin.
    return decal_mesh(triangles[..., :3] - .009 * normals, normals, uv, material)


def paint_uv_atlases(paint, shell, archive, text, output, decals):
    materials = {int(slot): block for slot, block in re.findall(
        r'        def Material "M(\d+)"([\s\S]*?)(?=\n        def Material |\n    }\n)', text)}
    recipe = {}
    for slot in paint.profile.body_slots:
        matches = [dict(mesh, uv=mesh["uv"] * [1, -1] + [0, 1])
                   for mesh in shell if mesh["material"] == slot and mesh["uv"] is not None]
        path = re.search(r'def Shader "BaseColor"[\s\S]*?inputs:file = @([^@]+)@', materials[slot])
        if not matches or path is None:
            continue
        base = archive.read(path[1])
        # Double the coarse source atlas before baking the widebody's bands.
        if paint.airframe == WIDEBODY:
            base = subprocess.check_output(["magick", "png:-", "-resize", "2048x2048", "PNG32:-"], input=base)
        base = read_png(base, 4)
        if slot in SHARED_UV_SLOTS.get(paint.airframe, ()):
            full_band = np.full(base.shape[0] * base.shape[1], paint.nose)
            image = paint.tint(full_band, base.reshape(-1, 4)).reshape(*base.shape[:2], 5)
            decals.append((image, [band_mesh(mesh, paint, len(decals)) for mesh in matches]))
            continue
        # Bake and dilate the mask with its color pixels at the UV seams.
        template = np.pad(base, ((0, 0), (0, 0), (0, 1)))
        pixels = bake(slot, template, matches, None, paint=lambda _, p, b, __: paint.tint(p[:, 2], b))
        recipe[f"M{slot}"] = save_stripe_texture(output, f"paint-{slot}", pixels)
    return recipe


def artwork():
    raw = subprocess.check_output(["rsvg-convert", "--zoom", "8", str(LOGO)])
    logo = read_png(raw, 4)[:, :, 3]
    title = rgba(logo[:, :1440], INK)
    symbol = rgba(logo[:, 1536:1888], INK)
    date = rgba(lettering("est. 1956", True), INK)
    badge = np.zeros((405, 352, 4), dtype=np.uint8)
    badge[:symbol.shape[0]] = symbol
    badge[361:392, 69:283] = resize(date, 214, 31)
    flag = np.broadcast_to(np.array([(26, 26, 28, 255), (207, 27, 38, 255), (255, 198, 29, 255)])[:, None],
                           (3, 5, 4)).astype(np.uint8)
    return title, badge, flag, rgba(lettering("condor.com", True), INK)


def mark(z, y, width, image):
    height = width * image.shape[0] / image.shape[1]
    return (z - width / 2, -y - height / 2, z + width / 2, -y + height / 2), image


def side_marks(decals, parts, marks, surface):
    left = min(box[0] for box, _ in marks) - .08
    top = min(box[1] for box, _ in marks) - .08
    right = max(box[2] for box, _ in marks) + .08
    bottom = max(box[3] for box, _ in marks) + .08
    scale = 72
    for side in (-1, 1):
        panel = np.zeros((round((bottom - top) * scale), round((right - left) * scale), 4), dtype=np.uint8)
        for box, image in marks:
            x0, y0, x1, y1 = [round((value - origin) * scale)
                              for value, origin in zip(box, (left, top, left, top))]
            stamp = resize(image, x1 - x0, y1 - y0)
            panel[y0:y1, x0:x1] = stamp[:, ::-1] if side > 0 else stamp

        def uv(points):
            _, y, z = points.transpose(2, 0, 1)
            return np.stack(((z - left) / (right - left), (-y - top) / (bottom - top)), axis=-1)

        def visible(mesh, points, normals):
            return surface(mesh, points, normals, side) & (normals[:, :, 0].mean(1) * side > .22)

        if not append_decal(decals, parts, panel, uv, visible):
            raise ValueError(f"No Condor decal faces on side {side}")


def add_belly(decals, paint, parts):
    z = np.linspace(paint.nose, paint.tail, 2048)
    opacity = paint.stripe(z)
    row = np.rint(255 + opacity[:, None] * (np.array(paint.profile.rgb) - 255)).astype(np.uint8)
    image = np.full((16, len(z), 5), 255, dtype=np.uint8)
    image[..., :3] = row
    image[..., 4] = np.rint(opacity * 255)
    panels = []
    for mesh in parts:
        if mesh["name"] not in ("Part8", "Part21", "Part22") or mesh["uv"] is None:
            continue
        points = mesh["p"][mesh["f"]]
        _, y, center = points.mean(1).T
        use = (abs(points[:, :, 0]).max(1) < 2.13) & (y < -2.01) & (y > -2.55)
        use &= (center > -16.3) & (center < 7.0)
        use &= np.isclose(mesh["uv"][mesh["f"]], .01).all(axis=(1, 2))
        if use.any():
            xyz = points[use]
            u = (xyz[:, :, 2].ravel() - paint.nose) / (paint.tail - paint.nose)
            uv = np.column_stack((u, np.full(len(u), .5)))
            panels.append(decal_mesh(xyz, mesh["n"][mesh["f"]][use], uv, len(decals)))
    if panels:
        decals.append((image, panels))


def write_decals(paint, shell, parts, marks, folder, output, decals):
    p = paint.profile
    title, badge, flag, website = marks
    widebody = paint.airframe == WIDEBODY

    title_z = paint.nose + p.title_distance
    forward_z = paint.nose + (5.38 if widebody else 3.95)
    body = [mark(title_z, -.35, p.title_width, title), mark(forward_z, .91, 1.21 if widebody else .73, badge)]
    if not p.tail_flag:
        body.append(mark(paint.tail - (14.2 if widebody else 10.65), -.09, .43, flag))
    if widebody:
        body.append(mark(paint.tail - 13.0, -.54, 2.83, website))

    def body_surface(_, points, __, side):
        x = points[:, :, 0].mean(1)
        return x * side > .67

    side_marks(decals, shell, body, body_surface)

    tail_y = p.crown + .74 * (paint.fin_top - p.crown)
    tail = [mark(paint.tail_badge, tail_y, 1.67 if widebody else 1.36, badge)]
    if p.tail_flag:
        tail.append(mark(paint.tail_badge, tail_y + 1.06, .38, flag))

    def tail_surface(_, points, __, side):
        x, y, z = points.mean(1).T
        return (x * side > .015) & (y > p.crown) & (z > 7)

    side_marks(decals, shell, tail, tail_surface)

    engine_name, span, z, y, width = p.engine
    engine = [mesh for mesh in parts if mesh["name"] == engine_name]

    def engine_surface(_, points, __, ___):
        return abs(points[:, :, 0].mean(1)) > span - (2.65 if widebody else 2.05)

    side_marks(decals, engine, [mark(z, y, width, badge)], engine_surface)

    span, z, y, width = WINGLET_MARKS[paint.airframe]
    tips = [mesh for mesh in parts if abs(mesh["p"][:, 0]).max() > span]

    def tip_surface(_, points, __, side):
        return points[:, :, 0].mean(1) * side > span

    side_marks(decals, tips, [mark(z, y, width, badge)], tip_surface)
    if paint.airframe == PROFILE_ATLAS:
        add_belly(decals, paint, parts)

    textures = {}
    recipe = {}
    for index, (image, _) in enumerate(decals):
        path = folder / f"artwork-{index}.png"
        if image.shape[2] == 5:
            recipe[f"M{index}"] = save_stripe_texture(output, f"stripe-decal-{index}", image)
            # Keep the texture binding and alpha behavior in the USDZ. The
            # material recipe supplies the actual texture for both map scales.
            placeholder = np.full((2, 2, 4), 255, dtype=np.uint8)
            if not np.all(image[..., 3] == 255):
                placeholder[0, 0, 3] = 0
            image = placeholder
        png(path, image)
        textures[index] = path.read_bytes()
    if recipe:
        (output / "decal-materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="OPAQUE" if np.all(image[..., 3] == 255) else "BLEND",
                        pbrMetallicRoughness=dict(baseColorTexture={"index": index},
                                                  metallicFactor=0, roughnessFactor=.48))
                   for index, (image, _) in enumerate(decals)],
        textures=[dict(source=index, sampler=0) for index in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    package = folder / "decals.usdz"
    write_package(source, [mesh for _, group in decals for mesh in group], package, texture_overrides=textures)
    subprocess.run(["usdchecker", "--arkit", str(package)], check=True)
    shutil.copyfile(package, output / package.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint all five airframes")
    args = parser.parse_args()
    if unknown := set(args.airframes) - PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    marks = artwork()
    for airframe in args.airframes or PROFILES:
        with tempfile.TemporaryDirectory(prefix="aerotrack-condor-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            usd = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(usd)], check=True)
            text = usd.read_text()
            parts = [mesh for _, mesh in meshes(text)]
            paint = Paint(airframe, parts)
            shell = exterior(paint, parts)
            output = folder / "condor"
            output.mkdir()
            decals = []
            if airframe == PROFILE_ATLAS:
                if MARKER not in text:
                    raise ValueError(f"{airframe} requires side-profile paint UVs")
                recipe = paint_profile_atlas(paint, parts, output)
            else:
                with zipfile.ZipFile(package) as archive:
                    recipe = paint_uv_atlases(paint, shell, archive, text, output, decals)
            write_decals(paint, shell, parts, marks, folder, output, decals)
            (output / "materials.json").write_text(json.dumps(recipe, indent=2) + "\n")
            shutil.copytree(output, RUNTIME / "Liveries" / airframe / "condor", dirs_exist_ok=True)
            print(f"{airframe}: wrote {len(recipe)} paint overrides and decals", flush=True)


if __name__ == "__main__":
    main()
