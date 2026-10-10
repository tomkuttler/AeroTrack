"""Build smaller texture variants for the map without changing the source assets."""

import struct
import subprocess
import sys
import tempfile
from pathlib import Path
from shutil import copyfile
from zipfile import ZipFile


MAX_TEXTURE_EDGE = 1024
IMAGE_SUFFIXES = {".jpg", ".jpeg", ".png"}
JPEG_FRAME_MARKERS = {0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF}


def texture_edge(image):
    header = image.read(24)
    if header.startswith(b"\x89PNG\r\n\x1a\n"):
        return max(struct.unpack(">II", header[16:24]))
    if header.startswith(b"\xff\xd8"):
        image.seek(2)
        while len(marker := image.read(2)) == 2 and marker[0] == 0xFF:
            while marker[1] == 0xFF:
                marker = b"\xff" + image.read(1)
            size = struct.unpack(">H", image.read(2))[0]
            if marker[1] in JPEG_FRAME_MARKERS:
                return max(struct.unpack(">BHH", image.read(5))[1:])
            image.seek(size - 2, 1)
    raise ValueError("Could not read PNG or JPEG dimensions")


def resize_texture(path):
    subprocess.run(
        ["/usr/bin/sips", "-Z", str(MAX_TEXTURE_EDGE), str(path)],
        check=True, stdout=subprocess.DEVNULL,
    )


def resize_package(source, target, work):
    with ZipFile(source) as package:
        members = [entry.filename for entry in package.infolist() if not entry.is_dir()]
        textures = []
        for name in members:
            if Path(name).suffix.lower() in IMAGE_SUFFIXES:
                with package.open(name) as image:
                    if texture_edge(image) > MAX_TEXTURE_EDGE:
                        textures.append(name)
        if not textures:
            return
        package.extractall(work)

    for name in textures:
        resize_texture(work / name)
    # Keep the original root layer first and let usdzip align each ZIP member.
    subprocess.run(["/usr/bin/usdzip", str(target), *members], cwd=work, check=True)


def build_variants(source_root, output_root):
    output_root.mkdir(parents=True, exist_ok=True)
    script_mtime = Path(__file__).stat().st_mtime_ns
    variants = set()

    for source in source_root.rglob("*"):
        suffix = source.suffix.lower()
        if not source.is_file() or suffix not in IMAGE_SUFFIXES | {".usdz"}:
            continue
        variant = output_root / source.relative_to(source_root)
        if variant.is_file() and variant.stat().st_mtime_ns >= max(source.stat().st_mtime_ns, script_mtime):
            variants.add(variant)
            continue

        with tempfile.TemporaryDirectory(dir=output_root) as directory:
            work = Path(directory)
            target = work / f"map{suffix}"
            if suffix == ".usdz":
                extracted = work / "package"
                extracted.mkdir()
                resize_package(source, target, extracted)
            else:
                with source.open("rb") as image:
                    oversized = texture_edge(image) > MAX_TEXTURE_EDGE
                if oversized:
                    copyfile(source, target)
                    resize_texture(target)

            if target.is_file():
                variant.parent.mkdir(parents=True, exist_ok=True)
                target.replace(variant)
                variants.add(variant)

    for old_variant in output_root.rglob("*"):
        if old_variant.is_file() and old_variant not in variants:
            old_variant.unlink()


if __name__ == "__main__":
    build_variants(Path(sys.argv[1]).resolve(), Path(sys.argv[2]).resolve())
