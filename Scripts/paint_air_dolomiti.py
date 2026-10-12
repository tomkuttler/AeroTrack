#!/usr/bin/env python3
"""Paint the supplied Air Dolomiti side profiles onto the bundled E-Jets."""

import argparse
from dataclasses import dataclass
import json
from pathlib import Path
import shutil
import subprocess
import tempfile
from types import SimpleNamespace
import zipfile

import numpy as np

from paint_a320 import png, read_png
from paint_a321neo_lufthansa import bake
from paint_austrian import fin_mapping
from paint_brussels import flag_images
from paint_ita import append_decal, crop, projection, resize
from paint_lufthansa_city import lettering
from prepare_a319 import sample
from prepare_a380 import ROOT, RUNTIME, write_package
from prepare_b747_400 import encode_jpeg, jpeg_pixels
from prepare_profile_paint_uvs import horizontal_stabilizer_faces, meshes


REFERENCES = ROOT / "AssetSources/Airlines/AirDolomiti"
LIVERY = "air-dolomiti"
TEAL = np.array([0, 151, 173])
NAVY = (11, 52, 83)
GRAY = (102, 120, 129)
WHITE = (248, 248, 246)
CROWN, WINDOW, FIN_ROOT = 1.86, .54, 2.16


@dataclass(frozen=True)
class Profile:
    roof: int
    window: int
    flag_x: int
    fin_emblem: tuple[int, int, int, int]
    winglet_z: float


PROFILES = {
    "E190": Profile(177, 212, 798, (1077, 82, 1173, 152), 3.05),
    "E195": Profile(176, 211, 873, (1157, 82, 1254, 152), 2.65),
}


def ink(color, alpha):
    return np.dstack((np.broadcast_to(color, alpha.shape+(3,)), np.rint(alpha))).astype(np.uint8)


def flags():
    _, eu = flag_images()
    italy = np.repeat([[0, 143, 93], [247, 247, 244], [212, 33, 42]], 18, axis=0)
    rgba = np.zeros((36, 120, 4), dtype=np.uint8)
    rgba[:, :54, :3] = eu
    rgba[:, 66:, :3] = italy
    rgba[:, :54, 3] = rgba[:, 66:, 3] = 255
    return rgba


class Paint:
    def __init__(self, airframe, image, fuselage):
        self.profile = profile = PROFILES[airframe]
        self.nose = fuselage["p"][:, 2].min()
        length = np.ptp(fuselage["p"][:, 2])
        width = np.flatnonzero((image[..., 3] > 128).any(0))[-1]+1
        self.scale = width/length
        self.fin_top = fuselage["p"][:, 1].max()
        self.fin_y, self.fin_left, self.fin_right = fin_mapping([fuselage], FIN_ROOT, self.fin_top, length)

        # Trace the long diagonal and the fin outline from the opaque pixels.
        # Restrict the scan to the tail so the winglet never counts as paint.
        offset = round(width*.75)
        red, green, blue, alpha = image[:, offset:].astype(float).transpose(2, 0, 1)
        teal = (green-red > 65) & (blue-red > 65) & (alpha > 215)
        ys = np.arange(12, 270)
        leading = offset+teal[ys].argmax(1)
        self.leading = np.polyfit(ys, leading, 1)
        ys = np.arange(12, profile.roof-6)
        trailing = width-1-teal[ys, :width-offset][:, ::-1].argmax(1)
        self.trailing = np.polyfit(ys, trailing, 1)
        outline = alpha[:profile.roof, :width-offset] > 185
        rows = np.flatnonzero(outline.any(1))
        self.ref_left = offset+np.interp(np.arange(profile.roof), rows, outline[rows].argmax(1))
        self.ref_right = width-1-np.interp(np.arange(profile.roof), rows, outline[rows, ::-1].argmax(1))
        # Join the fuselage diagonal to the fin's leading-edge strip. The
        # reference and the donor have differently shaped fin root fairings.
        fin_ref_y = self.fin_reference_y(self.fin_y)
        ref_left, ref_right = self.reference_chord(fin_ref_y)
        fraction = (np.polyval(self.leading, fin_ref_y)-ref_left)/(ref_right-ref_left)
        self.fin_front = self.fin_left+fraction*(self.fin_right-self.fin_left)
        shoulder_y = 3.25
        shoulder_z = np.interp(shoulder_y, self.fin_y, self.fin_front)
        y = self.body_y(FIN_ROOT)
        root_z = np.polyval(self.leading, y)/self.scale+self.nose
        lower_fin = self.fin_y < shoulder_y
        self.fin_front[lower_fin] = np.interp(self.fin_y[lower_fin], (FIN_ROOT, shoulder_y), (root_z, shoulder_z))
        # Anchor the aft edge to the bottom of the rudder on the runtime mesh.
        self.trailing_shift = (self.fin_right[0]-self.nose)*self.scale-np.polyval(self.trailing, y)

        left, top, right, bottom = profile.fin_emblem
        emblem = crop(image, profile.fin_emblem).astype(float)
        yy, xx = np.mgrid[top:bottom, left:right]
        # The bright leading-edge strip lies just ahead of the emblem.
        edge = np.clip((xx-np.polyval(self.leading, yy)-2)/2, 0, 1)
        self.emblem = np.rint(np.clip((emblem[..., 0]-112)/113, 0, 1)*emblem[..., 3]*edge).astype(np.uint8)

    def body_y(self, y):
        p = self.profile
        return p.window+(WINDOW-y)*(p.window-p.roof)/(CROWN-WINDOW)

    def fin_reference_y(self, y):
        return np.clip((self.fin_top-y)/(self.fin_top-FIN_ROOT), 0, 1)*self.body_y(FIN_ROOT)

    def reference_chord(self, y):
        rows = np.arange(len(self.ref_left))
        return np.interp(y, rows, self.ref_left), np.interp(y, rows, self.ref_right)

    def skin(self, _, points, base, __):
        x, y, z = points.T
        color = base.astype(float)
        shade = np.clip(color.mean(1)/240, .45, 1.08)
        body = np.flatnonzero((abs(x) < 1.72) & (z-self.nose > 26) & (y < FIN_ROOT+.02))
        ref_x = (z[body]-self.nose)*self.scale
        ref_y = self.body_y(y[body])
        front = np.polyval(self.leading, ref_y)
        rear = np.polyval(self.trailing, ref_y)+self.trailing_shift
        distance = np.minimum(ref_x-front, rear-ref_x)/self.scale
        coverage = np.clip(.5+distance*34, 0, 1)[:, None]
        color[body] += (TEAL*shade[body, None]-color[body])*coverage

        fin = np.flatnonzero((abs(x) < .38) & (z-self.nose > 26) & (y >= FIN_ROOT))
        height = y[fin]
        ref_y = self.fin_reference_y(height)
        leading = np.interp(height, self.fin_y, self.fin_left)
        trailing = np.interp(height, self.fin_y, self.fin_right)
        fraction = np.clip((z[fin]-leading)/np.maximum(trailing-leading, .02), 0, 1)
        ref_left, ref_right = self.reference_chord(ref_y)
        ref_x = ref_left+fraction*(ref_right-ref_left)
        coverage = np.clip((z[fin]-np.interp(height, self.fin_y, self.fin_front))*34+.5, 0, 1)
        # Project ink through the fin's actual chord. Both sides keep the
        # emblem's three diamonds aligned with the fin and rudder.
        left, top, right, bottom = self.profile.fin_emblem
        u, v = (ref_x-left)/(right-left), (ref_y-top)/(bottom-top)
        stamp = sample(self.emblem, u, v).ravel()
        paint = TEAL+(np.asarray(WHITE)-TEAL)*stamp[:, None]
        color[fin] += (paint*shade[fin, None]-color[fin])*coverage[:, None]

        tip = np.flatnonzero(abs(x) > 13.78)
        coverage = np.clip(.5+(abs(x[tip])-13.82)*24, 0, 1)
        u = (z[tip]-(self.profile.winglet_z-.28))/.56
        v = (.96-y[tip])/.42
        stamp = sample(self.emblem, u, v).ravel()
        paint = TEAL+(np.asarray(WHITE)-TEAL)*stamp[:, None]
        color[tip] += (paint*shade[tip, None]-color[tip])*coverage[:, None]
        return np.rint(color).clip(0, 255).astype(np.uint8)

    def fuselage_marks(self, image):
        p = self.profile
        title = (216, 180, 343, 205)
        shape = crop(image, title)
        red, _, blue, alpha = shape.astype(float).transpose(2, 0, 1)
        mask = np.clip((211-red)/157, 0, 1)*np.clip((blue-red-9)/45, 0, 1)
        nose = (90, 232, 116, 254)
        nose_shape = crop(image, nose)
        r, g, b, a = nose_shape.astype(float).transpose(2, 0, 1)
        nose_mask = np.clip((np.minimum(g-r, b-r)-21)/112, 0, 1)
        member, group = lettering("Member of"), lettering("LUFTHANSA GROUP", True)
        return [
            (title, ink(NAVY, mask*alpha), True),
            (nose, ink(TEAL, nose_mask*a), False),
            ((218, p.window+17, 240, p.window+23), ink(GRAY, member), True),
            ((218, p.window+24, 285, p.window+30), ink(GRAY, group), True),
            ((p.flag_x, p.window+12, p.flag_x+42, p.window+23), flags(), False),
        ]


def write_decals(design, image, fuselage, folder, output):
    decals = []
    marks = design.fuselage_marks(image)
    left = min(box[0] for box, _, _ in marks)-3
    top = min(box[1] for box, _, _ in marks)-3
    right = max(box[2] for box, _, _ in marks)+3
    bottom = max(box[3] for box, _, _ in marks)+3
    bounds = left, top, right, bottom
    scale = 3
    for side in (-1, 1):
        panel = np.zeros(((bottom-top)*scale, (right-left)*scale, 4), dtype=np.uint8)
        for (x0, y0, x1, y1), mark, text in marks:
            art = resize(mark, (x1-x0)*scale, (y1-y0)*scale)
            if side > 0 and text:
                art = art[:, ::-1]
            panel[(y0-top)*scale:(y1-top)*scale, (x0-left)*scale:(x1-left)*scale] = art

        def uv(points):
            _, y, z = points.transpose(2, 0, 1)
            ref_x = (z-design.nose)*design.scale
            return projection(np.stack((ref_x, design.body_y(y)), axis=-1), bounds)

        def surface(_, points, normals):
            x = points[:, :, 0].mean(1)
            return (x*side > .48) & (abs(x) < 1.65) & (normals[:, :, 0].mean(1)*side > .25)

        if not append_decal(decals, [fuselage], panel, uv, surface):
            raise ValueError(f"No Air Dolomiti decal faces on side {side}")

    textures = {}
    for index, (panel, _) in enumerate(decals):
        path = folder / f"artwork-{index}.png"
        png(path, panel)
        textures[index] = path.read_bytes()
    source = SimpleNamespace(doc=dict(
        materials=[dict(alphaMode="BLEND", pbrMetallicRoughness=dict(
            baseColorTexture={"index": index}, metallicFactor=0, roughnessFactor=.46)) for index in textures],
        textures=[dict(source=index, sampler=0) for index in textures],
        images=[dict(mimeType="image/png") for _ in textures],
        samplers=[dict(wrapS=33071, wrapT=33071)],
    ))
    package = folder / "decals.usdz"
    write_package(source, [mesh for _, group in decals for mesh in group], package, texture_overrides=textures)
    shutil.copyfile(package, output / package.name)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("airframes", nargs="*", metavar="AIRFRAME", help="Default: repaint E190 and E195")
    args = parser.parse_args()
    if unknown := set(args.airframes)-PROFILES.keys():
        parser.error(f"Unknown airframes: {', '.join(sorted(unknown))}")
    for airframe in args.airframes or PROFILES:
        with tempfile.TemporaryDirectory(prefix="aerotrack-air-dolomiti-") as temporary:
            folder = Path(temporary)
            package = RUNTIME / f"{airframe}.usdz"
            stage = folder / f"{airframe}.usda"
            subprocess.run(["usdcat", str(package), "-o", str(stage)], check=True)
            fuselage = next(mesh for _, mesh in meshes(stage.read_text()) if mesh["material"] == 0)
            image = read_png((REFERENCES / f"{airframe}.png").read_bytes(), 4)
            design = Paint(airframe, image, fuselage)
            with zipfile.ZipFile(package) as archive:
                base = jpeg_pixels(archive.read("0/texture-0.jpg"), 2048)
            exterior = dict(fuselage, uv=fuselage["uv"]*[1, -1]+[0, 1],
                            f=fuselage["f"][~horizontal_stabilizer_faces(fuselage)])
            painted = bake(0, base, [exterior], None, paint=design.skin)
            output = RUNTIME / "Liveries" / airframe / LIVERY
            output.mkdir(parents=True, exist_ok=True)
            (output / "paint-0.jpg").write_bytes(encode_jpeg(painted))
            write_decals(design, image, fuselage, folder, output)
            (output / "materials.json").write_text(json.dumps({"M0": {"baseColor": "paint-0.jpg"}}, indent=2)+"\n")
            print(f"{airframe}: wrote paint and decals", flush=True)


if __name__ == "__main__":
    main()
