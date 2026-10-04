#!/usr/bin/env python3
"""Build the white exterior of the supplied British Airways 747-400 GLB."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import tempfile

import numpy as np

from prepare_a319 import uv_triangle_samples
from prepare_a380 import GLB, ROOT, RUNTIME, write_package
from prepare_open_source_a320 import align, merge_material_parts


SOURCE = ROOT / "AssetSources/OpenSource/B747"
FILENAME = "boeing_747_400.glb"
AIRFRAME = "B747-400.usdz"
LENGTH_METERS = 70.66
WHITE = np.array([240, 244, 241])
FUSELAGE_IMAGES = {8, 16, 17, 18, 21, 22, 55, 57, 67, 68, 69, 71}
NACELLE_IMAGES = {42, 44, 47, 48}
WING_IMAGES = {19, 23, 41, 50}

# The embedded simulator export includes instruments, cabin meshes and alternate
# lit copies of the nacelles and windows. Keep the static exterior states.
OMIT_MATERIALS = {
    0, 1, 2, 3, 4, 5, 8, 11, 12, 13, 14, 15, 16, 27, 36, 37, 38, 39, 60, 71,
    73, 74, 75, 76, 77, 78, 79, 80, 81, 82, 83, 84, 85, 86, 91, 92,
}
MATERIAL_ALIASES = {
    10: 9, 50: 9, 65: 9,             # Nose skin and window surrounds
    22: 21, 31: 21, 66: 21,         # Right wing
    26: 25, 32: 25, 35: 25,         # Left wing
    51: 23, 62: 40, 67: 49, 87: 55,
    43: 41, 46: 41, 47: 41,         # Shared nacelle paint atlas
    94: 55, 95: 53,                 # Forward fuselage sections
}


def image_bytes(source, index):
    view = source.doc["bufferViews"][source.doc["images"][index]["bufferView"]]
    start = view.get("byteOffset", 0)
    return source.binary[start:start + view["byteLength"]]


def jpeg_pixels(data, size):
    raw = subprocess.run(
        ["magick", "jpeg:-", "-resize", f"{size}x{size}!", "-depth", "8", "rgb:-"],
        input=data, stdout=subprocess.PIPE, check=True,
    ).stdout
    return np.frombuffer(raw, dtype=np.uint8).reshape(size, size, 3).copy()


def encode_jpeg(pixels):
    height, width = pixels.shape[:2]
    return subprocess.run(
        ["magick", "-size", f"{width}x{height}", "-depth", "8", "rgb:-",
         "-sampling-factor", "4:4:4", "-quality", "91", "jpeg:-"],
        input=pixels.tobytes(), stdout=subprocess.PIPE, check=True,
    ).stdout


def borrow_paint(pixels, left, top, right, bottom, donor):
    """Replace lettering with nearby paint at the same vertical shade."""
    clean = np.median(pixels[top:bottom, donor:donor + 5], axis=1)
    pixels[top:bottom, left:right] = clean[:, None]


def expand_ink(ink, radius):
    for _ in range(radius):
        padded = np.pad(ink, 1)
        ink = (ink | padded[:-2, 1:-1] | padded[2:, 1:-1]
               | padded[1:-1, :-2] | padded[1:-1, 2:])
    return ink


def erase_titles(region, donor):
    red, _, blue = np.moveaxis(region.astype(np.int16), -1, 0)
    ink = expand_ink(blue - red > 9, 3)
    clean = np.median(donor, axis=1).astype(np.uint8)
    region[ink] = np.broadcast_to(clean[:, None], region.shape)[ink]


def strip_navy(pixels, navy, white):
    rgb = pixels.astype(float)
    # The base gray and the metal have little blue chroma. Move the blue
    # pigment toward white while retaining shadows, seams and antialiasing.
    chroma = rgb[:, :, 2] - rgb[:, :, 0]
    weight = np.clip((chroma - 4) / (navy[2] - navy[0] - 4), 0, 1)
    pixels[:] = np.rint(np.clip(rgb + weight[:, :, None] * (white - navy), 0, 255))


def strip_red(pixels):
    rgb = pixels.astype(float)
    chroma = rgb[:, :, 0] - np.maximum(rgb[:, :, 1], rgb[:, :, 2])
    weight = np.clip((chroma - 4) / 30, 0, 1)
    pixels[:] = np.rint(rgb + weight[:, :, None] * (WHITE - rgb))


def plain_fin(pixels):
    # The fin art uses halftone dots and a baked shadow. Cover the pigment
    # and its edges together so the flag does not show through in the render.
    red, green, blue = np.moveaxis(pixels.astype(np.int16), -1, 0)
    ink = (red - np.maximum(green, blue) > 16) | (blue - red > 14)
    pixels[expand_ink(ink, 4)] = (244, 248, 245)


def lighten_upper_wings(pixels, meshes):
    height, width = pixels.shape[:2]
    upper = np.zeros((height, width), dtype=bool)
    other = np.zeros_like(upper)
    for mesh in meshes:
        faces = mesh["f"]
        points_up = mesh["n"][faces, 1].mean(axis=1) > 0.35
        for coverage, surface in ((upper, faces[points_up]), (other, faces[~points_up])):
            for rows, cols, _ in uv_triangle_samples(dict(mesh, f=surface), width, height):
                coverage[rows, cols] = True

    # Extend over the top-side UV edges for filtered sampling. Keep the
    # underside islands and darker markings on the wing's original paint.
    paint = expand_ink(upper, 2) & ~other
    colors = pixels[paint].astype(float)
    gray = np.clip((40 - np.ptp(colors, axis=1)) / 20, 0, 1)
    light = np.clip((colors.mean(axis=1) - 75) / 45, 0, 1)
    alpha = (0.68 * gray * light)[:, None]
    pixels[paint] = np.rint(colors + (WHITE - colors) * alpha)


def white_jpeg(source, index, meshes):
    size = 1024 if index in FUSELAGE_IMAGES or index in (26, 30) else 512
    pixels = jpeg_pixels(image_bytes(source, index), size)
    step = size // 512

    def box(left, top, right, bottom):
        return pixels[top * step:bottom * step, left * step:right * step]

    def clean(left, top, right, bottom, donor):
        borrow_paint(pixels, left * step, top * step, right * step, bottom * step, donor * step)

    if index in FUSELAGE_IMAGES:
        if index in (8, 21):
            # The red and blue ribbon crosses the top of the door. Restore
            # its outline from the matching unbranded section farther aft.
            door_atlas = jpeg_pixels(image_bytes(source, 16 if index == 8 else 18), size)
            clean(344, 73, 512, 201, 333)
            box(370, 170, 432, 201)[:] = door_atlas[170 * step:201 * step, 314 * step:376 * step]
            clean(432, 208, 447, 226, 450)
            clean(291, 358, 339, 387, 351)
        elif index in (16, 18):
            # Crests are gray, unlike the neighboring navy lettering.
            erase_titles(box(0, 145, 170, 201), box(175, 145, 182, 201))
            clean(199, 141, 274, 204, 180)
        elif index in (55, 57):
            # Carry the fine gray upper-deck door frame across the stripe.
            frame = np.median(box(128, 74, 186, 79), axis=0)
            clean(0, 80, 312, 133, 319)
            box(128, 80, 186, 133)[:] = frame
            clean(0, 157, 29, 188, 41)
            erase_titles(box(62, 144, 512, 204), box(43, 144, 55, 204))
            clean(330, 209, 348, 226, 352)
        elif index in (67, 68):
            clean(229, 250, 377, 280, 205)
        elif index in (69, 71):
            strip_red(box(115, 60, 512, 256))
        strip_navy(pixels, np.array([5, 28, 69]), WHITE)
    elif index in (26, 30):
        clean(234, 82, 281, 109, 217)  # Tail fleet letters
        plain_fin(box(0, 95, 512, 512))
    elif index in NACELLE_IMAGES:
        clean(69, 102, 108, 157, 111)
        clean(69, 354, 108, 411, 111)
        strip_navy(pixels, np.array([11, 39, 90]), WHITE)
    elif index == 41:
        # The opposite wing has the same panel layout without the registration.
        donor = jpeg_pixels(image_bytes(source, 50), size)
        box(42, 161, 126, 236)[:] = donor[161:236, 42:126]

    if index in WING_IMAGES:
        lighten_upper_wings(pixels, meshes)
    return encode_jpeg(pixels)


def exterior_meshes(meshes):
    parts = []
    for mesh in meshes:
        material = mesh["material"]
        if material not in OMIT_MATERIALS:
            parts.append(dict(mesh, material=MATERIAL_ALIASES.get(material, material)))
    return parts


def remove_overlapping_faces(mesh):
    # Lighting states can carry different normals for the same triangles.
    # Compare geometric vertices independently of shading and winding.
    _, positions = np.unique(np.round(mesh["p"], 5), axis=0, return_inverse=True)
    faces = mesh["f"]
    _, unique = np.unique(np.sort(positions[faces], axis=1), axis=0, return_index=True)
    faces = faces[np.sort(unique)]
    used, indices = np.unique(faces, return_inverse=True)
    return dict(material=mesh["material"], f=indices.reshape(-1, 3), p=mesh["p"][used],
                n=mesh["n"][used], uv=mesh["uv"][used] if mesh["uv"] is not None else None)


def prepare_materials(source, meshes):
    material_images = {}
    for index in {mesh["material"] for mesh in meshes}:
        material = source.doc["materials"][index]
        # Map lighting replaces the simulator's baked lighting states.
        for key in ("emissiveTexture", "emissiveFactor", "normalTexture", "extensions"):
            material.pop(key, None)
        pbr = material["pbrMetallicRoughness"]
        if texture := pbr.get("baseColorTexture"):
            image = source.doc["textures"][texture["index"]]["source"]
            material_images[index] = image
            pbr["baseColorFactor"] = [1, 1, 1, 1]
        pbr.update(metallicFactor=0, roughnessFactor=0.48)
    return {i: white_jpeg(source, i, [mesh for mesh in meshes if material_images.get(mesh["material"]) == i])
            for i in set(material_images.values()) if source.doc["images"][i]["mimeType"] == "image/jpeg"}


def aligned_exterior(meshes):
    meshes = exterior_meshes(meshes)
    # The flattened source has +Y up and its nose points along +Z.
    pivot, scale = align(meshes, (0.32, 0.41), LENGTH_METERS, np.diag([-1, 1, -1]))
    meshes = [remove_overlapping_faces(mesh) for mesh in merge_material_parts(meshes)]
    return meshes, pivot, scale


def convert():
    source = GLB(SOURCE / FILENAME)
    meshes = source.meshes()
    source_triangles = sum(len(mesh["f"]) for mesh in meshes)
    meshes, pivot, scale = aligned_exterior(meshes)

    with tempfile.TemporaryDirectory(prefix="aerotrack-b744-") as folder:
        package = Path(folder) / AIRFRAME
        write_package(source, meshes, package, normalize_png=True,
                      texture_overrides=prepare_materials(source, meshes))
        shutil.copyfile(package, RUNTIME / AIRFRAME)

    points = np.concatenate([mesh["p"] for mesh in meshes])
    return dict(source=FILENAME, sha256=hashlib.sha256(source.raw).hexdigest(),
                attribution=source.doc["asset"]["extras"], runtime=AIRFRAME,
                sourceTriangles=source_triangles, triangles=sum(len(mesh["f"]) for mesh in meshes),
                meshes=len(meshes), sourceWorldPivot=pivot.tolist(), metersPerSourceUnit=scale,
                bounds=[points.min(0).tolist(), points.max(0).tolist()])


if __name__ == "__main__":
    record = convert()
    (SOURCE / "manifest-400.json").write_text(json.dumps(record, indent=2) + "\n")
    print(f'{AIRFRAME}: {record["sourceTriangles"]:,} → {record["triangles"]:,} triangles')
