#!/usr/bin/env python3
"""Paint the supplied Lufthansa Cargo profile onto AeroTrack's 777 Freighter."""

import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import zipfile

import numpy as np

from lufthansa_colors import NAVY
from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_austrian import fin_mapping
from paint_ita import append_decal, crop, projection, resize
from paint_lufthansa_city import ARTWORK, lettering
from paint_swiss import wrap_u
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, jpeg_pixels
from prepare_e190 import shell_components
from prepare_profile_paint_uvs import meshes


REFERENCE = ROOT / "AssetSources/Airlines/LufthansaCargo/B777F.png"
AIRFRAME = "B777F"
LIVERY = "lufthansa-cargo"
ROOF, BELLY = 320, 531
CROWN_Y, BELLY_Y = 3.22, -3.26
TITLE = (279, 345, 754, 406)
TYPE = (282, 429, 357, 439)
NOSE_EMBLEM = (79, 429, 109, 459)
FLAG = (1553, 425, 1573, 439)
TAIL_CENTER = (1951., 244.)
TAIL_DIAMETER = 135.


def ink(alpha, rgb):
    return np.dstack((np.broadcast_to(rgb, alpha.shape+(3,)), alpha)).astype(np.uint8)


def title_mask(image):
    red, _, blue, alpha = crop(image, TITLE).astype(float).transpose(2, 0, 1)
    coverage = np.clip((blue-red-14)/59, 0, 1)*np.clip((172-red)/119, 0, 1)
    return np.rint(coverage*alpha).astype(np.uint8)


def german_flag():
    colors = np.array([(21, 20, 24), (220, 33, 34), (255, 205, 32)], dtype=np.uint8)
    rgb = np.repeat(np.repeat(colors, 12, axis=0)[:, None], 60, axis=1)
    return np.dstack((rgb, np.full(rgb.shape[:2], 255, dtype=np.uint8)))


class Paint:
    def __init__(self, image, parts):
        points = np.concatenate([mesh["p"][mesh["f"].ravel()] for mesh in parts])
        self.nose = float(points[:, 2].min())
        length = float(np.ptp(points[:, 2]))
        self.fin_top = float(points[:, 1].max())
        opaque = image[..., 3]>155
        columns = np.flatnonzero(opaque.any(0))
        self.origin = columns[0]
        self.scale = (columns[-1]-columns[0])/length
        self.crane = read_png((ARTWORK/"crane.png").read_bytes(), 4)[..., 3]

        # Align the circle with the supplied profile at its mid-height. The
        # mesh and the artwork use slightly different fin chord proportions.
        cx, cy = TAIL_CENTER
        self.logo_y = self.fin_top-(self.fin_top-CROWN_Y)*cy/ROOF
        heights, leading, trailing = fin_mapping(parts, CROWN_Y+.06, self.fin_top, length)
        ref_leading, ref_trailing = 2073-cy, 2141-.39*cy
        fraction = (cx-ref_leading)/(ref_trailing-ref_leading)
        chord = [np.interp(self.logo_y, heights, edge) for edge in (leading, trailing)]
        self.logo_z = np.interp(fraction, (0, 1), chord)
        self.logo_diameter = TAIL_DIAMETER/self.scale

    def profile_x(self, z):
        return self.origin+(z-self.nose)*self.scale

    def profile_y(self, y):
        below = ROOF+(CROWN_Y-y)*(BELLY-ROOF)/(CROWN_Y-BELLY_Y)
        above = ROOF*(self.fin_top-y)/(self.fin_top-CROWN_Y)
        return np.where(y>CROWN_Y, above, below)

    def skin(self, _, positions, base, __):
        x, y, z = positions.T
        sx, sy = self.profile_x(z), self.profile_y(y)
        color = base.astype(float)
        shade = np.clip(color.mean(1)/238, .44, 1.06)
        fin = (abs(x)<.88)&(y>CROWN_Y+.02)&(z>17)
        barrel = (abs(x)<3.34)&(y>BELLY_Y-.21)&(y<=CROWN_Y+.05)
        # The straight forward edge continues from the fin onto the belly.
        # Its aft edge leaves the APU cone in the white finish from the profile.
        leading = 2073-sy
        trailing = 2141-.39*sy
        distance = np.minimum(sx-leading, np.where(fin, np.inf, trailing-sx))/self.scale
        coverage = np.clip(.5+distance*44, 0, 1)*(fin|barrel)
        color += (NAVY*shade[:, None]-color)*coverage[:, None]

        chosen = np.flatnonzero(fin)
        radius = self.logo_diameter/2
        u = (z[chosen]-self.logo_z+radius)/self.logo_diameter
        v = (self.logo_y+radius-y[chosen])/self.logo_diameter
        # The same Z projection makes the crane face the nose on both sides.
        logo = sample(self.crane, u, v)*coverage[chosen, None]
        color[chosen] += (248*shade[chosen, None]-color[chosen])*logo
        return np.rint(color).clip(0, 255).astype(np.uint8)


def tail_skin(mesh):
    # The fin, tailcone, and horizontal stabilizers share M1. Exclude the
    # complete stabilizer shells so their inboard roots keep the base finish.
    excluded = np.zeros(len(mesh["p"]), dtype=bool)
    for indices in shell_components(mesh):
        points = mesh["p"][indices]
        if len(indices)>10 and points[:, 2].min()>20 and np.ptp(points[:, 0])>4.5:
            excluded[indices] = True
    faces = mesh["f"][~excluded[mesh["f"]].any(1)]
    return wrap_u(dict(mesh, f=faces, uv=mesh["uv"]*[1, -1]+[0, 1]))


def write_marks(design, image, parts, folder, output):
    labels = [
        (TITLE, ink(title_mask(image), NAVY), True),
        (TYPE, ink(lettering("Boeing 777 Freighter", True), NAVY), True),
        (NOSE_EMBLEM, ink(design.crane, NAVY), False),
        (FLAG, german_flag(), False),
    ]
    # Keep the aft flag in a small independent panel so the map texture
    # downsampling preserves the forward type label and nose emblem.
    groups = (labels[:-1], labels[-1:])
    exterior = [mesh for mesh in parts if mesh["material"] in (0, 1, 2)]
    decals = []
    for marks in groups:
        left = min(box[0] for box, _, _ in marks)-3
        top = min(box[1] for box, _, _ in marks)-3
        right = max(box[2] for box, _, _ in marks)+3
        bottom = max(box[3] for box, _, _ in marks)+3
        bounds = left, top, right, bottom
        scale = 3
        for side in (-1, 1):
            panel = np.zeros(((bottom-top)*scale, (right-left)*scale, 4), dtype=np.uint8)
            for (x0, y0, x1, y1), art, text in marks:
                mark = resize(art, (x1-x0)*scale, (y1-y0)*scale)
                if side>0 and text:
                    mark = mark[:, ::-1]
                panel[(y0-top)*scale:(y1-top)*scale, (x0-left)*scale:(x1-left)*scale] = mark

            def uv(points):
                _, y, z = points.transpose(2, 0, 1)
                return projection(np.stack((design.profile_x(z), design.profile_y(y)), axis=-1), bounds)

            def surface(_, points, normals):
                x = points[:, :, 0].mean(1)
                return (x*side>.44)&(abs(x)<3.32)&(normals[:, :, 0].mean(1)*side>.16)

            if not append_decal(decals, exterior, panel, uv, surface):
                raise ValueError(f"{AIRFRAME}: no marking faces on side {side} for {bounds}")

    textures = {}
    for index, (panel, _) in enumerate(decals):
        texture = folder/f"artwork-{index}.png"
        png(texture, panel)
        textures[index] = texture.read_bytes()
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
            baseColorTexture={"index": i}, metallicFactor=0, roughnessFactor=.52)) for i in textures],
        textures=[dict(source=i, sampler=0) for i in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    package = folder/"decals.usdz"
    write_package(source, [mesh for _, group in decals for mesh in group], package, texture_overrides=textures)
    shutil.copyfile(package, output/package.name)


def main():
    with tempfile.TemporaryDirectory(prefix="aerotrack-lufthansa-cargo-") as temporary:
        folder = Path(temporary)
        package = RUNTIME/f"{AIRFRAME}.usdz"
        stage = folder/f"{AIRFRAME}.usda"
        subprocess.run(["usdcat", str(package), "-o", str(stage)], check=True)
        parts = [mesh for _, mesh in meshes(stage.read_text())]
        image = read_png(REFERENCE.read_bytes(), 4)
        design = Paint(image, parts)
        with zipfile.ZipFile(package) as archive:
            base = jpeg_pixels(archive.read("0/texture-3.jpg"), 2048)
        tail = next(mesh for mesh in parts if mesh["material"] == 1)
        paint = bake(1, base, [tail_skin(tail)], None, paint=design.skin)
        output = RUNTIME/"Liveries"/AIRFRAME/LIVERY
        output.mkdir(parents=True, exist_ok=True)
        (output/"paint-1.jpg").write_bytes(encode_jpeg(paint))
        write_marks(design, image, parts, folder, output)
        (output/"materials.json").write_text(json.dumps({"M1": {"baseColor": "paint-1.jpg"}}, indent=2)+"\n")
        print(f"{AIRFRAME}: wrote Lufthansa Cargo paint and decals", flush=True)


if __name__ == "__main__":
    main()
