"""Shared Lufthansa mainline paint; excludes Lufthansa City, A380 and 747-8.

LH Deep Blue's digital sRGB reference is #05164D (5, 22, 77):
https://brandfetch.com/lufthansa.com
https://newsroom.lufthansagroup.com/en/heritage-meets-the-future-lufthansa-presents-a-new-brand-design/
This is a digital albedo reference, not a physical aircraft-paint formulation.
"""

import subprocess

import numpy as np

from paint_a320 import png, read_png


NAVY = np.array([5., 22., 77.])
# Decode sRGB's transfer function, then convert linear sRGB to linear Display P3.
# The runtime recipe's baseColorLinearP3 must not contain gamma-encoded RGB.
_srgb = NAVY / 255
_linear = np.where(_srgb <= 0.04045, _srgb / 12.92, ((_srgb + 0.055) / 1.055) ** 2.4)
LINEAR_P3 = (np.array([
    [0.82259287, 0.17753395, 0.0],
    [0.03319951, 0.96678350, 0.0],
    [0.01708535, 0.07239572, 0.91030148],
]) @ _linear).tolist()


def recolor_ink(pixels, original, region=None):
    """Replace navy pigment, preserving neutral seams/shadows and antialiasing.

    Only inspected paint islands are supplied by the callers. Blue chroma
    measures ink coverage, so neutral details and other-colored markings stay.
    Alpha is retained verbatim, including partially covered decal texels.
    """
    result = pixels.copy()
    color = pixels[:, :, :3].astype(float)
    red, green, blue = np.moveaxis(color, -1, 0)
    ink = (blue - red > 2) & (blue - green > 2) & (blue - red > 1.8 * (green - red))
    if region is not None:
        ink &= region
    original = np.asarray(original)
    coverage = np.clip((blue - red) / (original[2] - original[0]), 0, 1.35)
    color += coverage[:, :, None] * (NAVY - original)
    result[ink, :3] = np.rint(np.clip(color[ink], 0, 255)).astype(np.uint8)
    return result


def normalize_texture(path, airframe, index=0):
    """Normalize imported source paint after the converter's normal resizing.

    Boxes are expressed in the inspected 1K UV layout. Exclude cabin glazing,
    mechanical islands, EU flags, alliance badges and unrelated source artwork.
    Call on freshly exported source textures, not on already normalized paint.
    """
    data = subprocess.check_output(["magick", str(path), "png:-"])
    pixels = read_png(data, 4)
    height, width = pixels.shape[:2]
    y, x = np.indices((height, width))
    x, y = x * 1024 / width, y * 1024 / height
    region = np.zeros((height, width), dtype=bool)

    def box(left, top, right, bottom):
        return (x >= left) & (x < right) & (y >= top) & (y < bottom)

    if airframe == "A320-200":
        original = (0, 25, 70)
        for bounds in ((0, 0, 604, 281), (610, 771, 874, 840),
                       (115, 288, 130, 328), (513, 271, 530, 312)):
            region |= box(*bounds)
        # Trace the title/window boundary rather than recoloring the glazing.
        for left, top, right, bottom, first, last, side in (
            (146, 721, 202, 872, 149.9, 162.8, -1),
            (435, 704, 510, 861, 496.0, 483.0, 1),
        ):
            edge = first + (last - first) * (y - top) / (bottom - top)
            region |= box(left, top, right, bottom) & ((x - edge) * side < 0)
    elif airframe == "A321":
        original = (5, 20, 73) if index == 13 else (4, 21, 76)
        boxes = {
            0: [(414, 195, 952, 692)], 2: [(414, 195, 952, 692)],
            4: [(190, 208, 673, 804)],
            7: [(228, 452, 282, 513), (441, 610, 838, 698)],
            15: [(228, 452, 282, 513), (441, 610, 838, 698)],
            11: [(1829 / 2, 1055 / 2, 1935 / 2, 1124 / 2)],
            13: [(0, 690, 1024, 1024)],
        }
        for bounds in boxes[index]:
            region |= box(*bounds)
    elif airframe == "A330-300":
        original = (16, 27, 63)
        for bounds in ((485, 14, 667, 44), (485, 238, 667, 268),
                       (386, 59, 406, 77), (386, 207, 406, 225),
                       (113, 190, 369, 388), (149, 441, 404, 639),
                       (327, 739, 630, 873), (327, 890, 630, 1024)):
            region |= box(*bounds)
    elif airframe == "A340-300":
        original = (0, 14, 53)
        for bounds in ((476, 16, 615, 45), (476, 236, 615, 264),
                       (0, 550, 605, 744)):
            region |= box(*bounds)
    else:
        raise ValueError(f"No imported Lufthansa paint mapping for {airframe}")

    result = recolor_ink(pixels, original, region)
    if path.suffix == ".png":
        png(path, result)
    else:
        subprocess.run(["magick", "-size", f"{width}x{height}", "-depth", "8", "rgba:-",
                        "-sampling-factor", "4:4:4", "-quality", "95", str(path)],
                       input=result.tobytes(), check=True)
