"""Remove airline markings from the supplied A320-200 and A321-200 UV atlases."""

import numpy as np

from paint_a320 import png, read_png


A321_WHITE_ROUGHNESS = 0.48
A321_PAINT_MATERIALS = (0, 1, 2, 3, 12, 13, 14, 15, 16)


def clean_a319_identifiers(base):
    """Remove markings inherited from the A319 White atlas before repainting."""
    base = base.copy()
    for left, top, right, bottom in (
        (100, 1462, 150, 1502), (103, 1990, 149, 2031),
        (492, 1730, 546, 1771), (493, 1791, 550, 1838),
        (1798, 1494, 1882, 1531), (1797, 970, 1882, 1007),
        (1540, 1018, 1727, 1043), (1540, 1540, 1727, 1570),
        (550, 1085, 683, 1115), (550, 1611, 683, 1641),
        (200, 600, 244, 623), (200, 758, 244, 786),
        (1490, 708, 1534, 730), (1635, 620, 1720, 700), (1760, 570, 1850, 658),
    ):
        base[top:bottom, left:right, :3] = (235, 235, 235)
    wing = base[255:405, 1370:1670, :3]
    wing[wing.mean(axis=2) < 160] = (209, 209, 209)
    return base


def read_atlas(source, index):
    image = source.doc["images"][index]
    view = source.doc["bufferViews"][image["bufferView"]]
    start = view.get("byteOffset", 0)
    return read_png(bytes(source.binary[start:start + view["byteLength"]]), 4).copy()


def save_atlas(folder, index, pixels):
    path = folder / f"white-paint-{index}.png"
    png(path, pixels)
    return path.read_bytes()


def replace_navy(region, navy, white):
    """Use blue chroma to repaint the original color and its antialiased edges."""
    color = region[:, :, :3].astype(np.float32)
    blue_chroma = color[:, :, 2] - color[:, :, 1]
    navy_chroma = navy[2] - navy[1]
    opacity = np.clip(blue_chroma / navy_chroma, 0, 1)
    shift = np.subtract(white, navy)
    region[:, :, :3] = np.rint(np.clip(color + opacity[:, :, None] * shift, 0, 255))


def a320_white_atlas(source, folder):
    pixels = read_atlas(source, 0)
    factor = pixels.shape[0] // 1024

    # These boxes use the 1K atlas coordinates. Work at source resolution
    # so the repaint is antialiased by the normal USDZ texture downsampling.
    def region(left, top, right, bottom):
        return pixels[top * factor:bottom * factor, left * factor:right * factor]

    white = (238, 238, 238)
    # Cover the crane graphics before recoloring the aft fuselage and tail.
    for box in ((190, 12, 273, 144), (369, 10, 459, 137), (262, 31, 382, 70)):
        region(*box)[:, :, :3] = white
    replace_navy(region(0, 0, 604, 281), (0, 25, 70), white)
    replace_navy(region(610, 771, 874, 840), (0, 25, 70), white)

    # Trace the gap between each title and its window row. Fill the navy
    # letter mask and its antialiasing fringe with the surrounding white paint.
    for left, top, right, bottom, first, last, window_side in (
        (146, 721, 202, 872, 149.9, 162.8, -1),
        (435, 704, 510, 861, 496.0, 483.0, 1),
    ):
        title = region(left, top, right, bottom)
        red, green, blue = np.moveaxis(title[:, :, :3].astype(np.int16), -1, 0)
        ink = (blue - green - np.maximum(0, green - red) * 0.65) > 5
        radius = 2 * factor
        padded = np.pad(ink, radius)
        height, width = ink.shape
        fringe = np.zeros_like(ink)
        for dy in (0, radius, 2 * radius):
            for dx in (0, radius, 2 * radius):
                fringe |= padded[dy:dy + height, dx:dx + width]
        edge = np.linspace(first, last, height)[:, None]
        x = left + np.arange(width) / factor
        title[fringe & ((x - edge) * window_side < 0), :3] = white
    for box in ((115, 288, 130, 328), (513, 271, 530, 312)):
        region(*box)[:, :, :3] = white
    return {0: save_atlas(folder, 0, pixels)}


def a321_white_atlases(source, folder):
    overrides = {}
    white = (234, 237, 234)
    for index in (0, 2, 4, 7, 11, 13, 15):
        pixels = read_atlas(source, index)
        if index in (0, 2):
            # Aft fuselage sides, including the registration and flag.
            replace_navy(pixels[195:692, 414:952], (4, 21, 76), white)
            pixels[555:590, 338:499, :3] = pixels[590:625, 338:499, :3]
        elif index == 4:
            # Tailcone, including the blue door panel. The door outline stays.
            replace_navy(pixels[208:804, 190:673], (4, 21, 76), white)
        elif index in (7, 15):
            # Nose crane, alliance emblem, yellow placard, aircraft name and title.
            for left, top, right, bottom in (
                (228, 452, 282, 513), (309, 553, 341, 595), (433, 544, 454, 596),
                (452, 465, 539, 502), (441, 610, 838, 698),
            ):
                pixels[top:bottom, left:right, :3] = white
        elif index == 11:
            # The last two registration letters are repeated on the gear door.
            pixels[1055:1124, 1829:1935, :3] = pixels[1055:1124, 1940:1941, :3]
        elif index == 13:
            # The fin shares its atlas with wheels and stabilizers.
            y, x = np.ogrid[:1024, :1024]
            for center in (148, 845):
                pixels[(x - center) ** 2 + (y - 815) ** 2 <= 79 ** 2, :3] = (5, 20, 73)
            replace_navy(pixels[690:], (5, 20, 73), white)
        overrides[index] = save_atlas(folder, index, pixels)

    return overrides
