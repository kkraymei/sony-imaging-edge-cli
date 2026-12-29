"""Compare IEDT optics exports and their CLI JSON.

Without options, compare <stem>-on/off.jpg. With --matrix, compare the four
distortion/geometric-aberration combinations of 16-bit RGB TIFF output.
"""
import argparse
import json
from pathlib import Path

import numpy as np
from PIL import Image


def compare(base):
    settings = []
    images = []
    for mode, code in (("on", 1), ("off", 2)):
        name = f"{base}-{mode}"
        result = json.loads(Path(name + ".json").read_text(encoding="utf-8-sig"))
        if "error" in result:
            raise ValueError(result["error"])
        config = result["settings"]
        for key in ("DistortionCorrection", "ColorAberrationCorrection"):
            if config["raw"].pop(key) != code:
                raise ValueError(f"{name}: unexpected {key}")
        settings.append(config)
        with Image.open(name + ".jpg") as im:
            info = result["image"]
            if (im.size != (info["Width"], info["Height"]) or im.mode != "RGB"
                    or im.getexif().get(274, 1) != info["orientation"]):
                raise ValueError(f"{name}: unexpected image properties")
            im.load()
            images.append(im.copy())
    a, b = images
    if settings[0] != settings[1] or a.size != b.size or a.getexif().get(274, 1) != b.getexif().get(274, 1):
        raise ValueError(f"{base}: settings or geometry differ")
    changed = total = 0
    for y in range(0, a.height, 128):
        box = (0, y, a.width, min(a.height, y + 128))
        delta = np.abs(np.asarray(a.crop(box), dtype=np.int16) - np.asarray(b.crop(box)))
        changed += int(np.count_nonzero(delta.any(axis=2)))
        total += int(delta.sum())
    pixels = a.width * a.height
    print(f"{base} {a.width}x{a.height} changed={changed}/{pixels} RGB_MAE={total/(3*pixels):.6f}")
    if not changed:
        raise ValueError(f"{base}: identical decoded pixels")


MATRIX_STATES = (
    ("off-off", 2, 2),
    ("off-on", 2, 1),
    ("on-off", 1, 2),
    ("on-on", 1, 1),
)

# Each edge changes one correction while holding the other one fixed.
MATRIX_EDGES = (
    ("distortion", "ca", "off", "off-off", "on-off"),
    ("distortion", "ca", "on", "off-on", "on-on"),
    ("ca", "distortion", "off", "off-off", "off-on"),
    ("ca", "distortion", "on", "on-off", "on-on"),
)


def matrix_image_properties(name, result):
    """Validate one native uint16 RGB TIFF against its CLI JSON."""
    import tifffile

    path = Path(name + ".tif")
    info = result["image"]
    with tifffile.TiffFile(path) as tif:
        if len(tif.pages) != 1:
            raise ValueError(f"{name}: expected one TIFF page")
        page = tif.pages[0]
        bits = page.bitspersample
        bits = (tuple(bits) if isinstance(bits, (tuple, list))
                else (int(bits),) * page.samplesperpixel)
        if (page.dtype != np.uint16 or len(bits) != 3
                or any(int(bits_per_sample) != 16 for bits_per_sample in bits)):
            raise ValueError(f"{name}: expected native uint16 RGB TIFF")
        if (int(page.samplesperpixel) != 3 or int(page.photometric) != 2
                or int(page.planarconfig) != 1
                or len(page.shape) != 3 or page.shape[2] != 3):
            raise ValueError(f"{name}: expected contiguous RGB samples")
        orientation_tag = page.tags.get("Orientation")
        orientation = (1 if orientation_tag is None
                       else int(orientation_tag.value))
        width, height = int(page.imagewidth), int(page.imagelength)
        if page.shape[:2] != (height, width):
            raise ValueError(f"{name}: unexpected TIFF array geometry")

    if info["depth"] != 16:
        raise ValueError(f"{name}: JSON depth is not 16")
    if (width, height) != (info["Width"], info["Height"]):
        raise ValueError(f"{name}: TIFF size does not match JSON")
    if orientation != info["orientation"]:
        raise ValueError(f"{name}: TIFF orientation does not match JSON")
    swap = orientation >= 5
    display_width, display_height = ((height, width) if swap
                                     else (width, height))
    if ("displayWidth" in info and info["displayWidth"] != display_width
            or "displayHeight" in info and info["displayHeight"] != display_height):
        raise ValueError(f"{name}: JSON display geometry is inconsistent")
    return width, height, orientation


def compare_matrix(base):
    """Compare four TIFF16 optics combinations, distortion first then CA."""
    import tifffile

    settings = []
    geometry = []
    names = []
    for state, distortion, ca in MATRIX_STATES:
        name = f"{base}-{state}"
        names.append((name, state))
        result = json.loads(Path(name + ".json").read_text(encoding="utf-8-sig"))
        if "error" in result:
            raise ValueError(f"{name}: {result['error']}")
        config = result["settings"]
        raw = config["raw"]
        for key, expected in (("DistortionCorrection", distortion),
                              ("ColorAberrationCorrection", ca)):
            actual = raw.pop(key, None)
            if actual != expected:
                raise ValueError(f"{name}: {key}={actual}, expected {expected}")
        settings.append(config)
        geometry.append(matrix_image_properties(name, result))

    for (name, state), config, shape in zip(names[1:], settings[1:], geometry[1:]):
        if config != settings[0]:
            raise ValueError(f"{name}: settings differ beyond optics ({state})")
        if shape != geometry[0]:
            raise ValueError(f"{name}: geometry differs ({state})")

    arrays = {}
    try:
        for name, state in names:
            arrays[state] = tifffile.memmap(name + ".tif", mode="r")
            if arrays[state].dtype != np.uint16:
                raise ValueError(f"{name}: memmap is not native uint16")
        width, height, _ = geometry[0]
        pixels = width * height
        results = {edge[0] + edge[2]: [0, 0] for edge in MATRIX_EDGES}
        for y in range(0, height, 128):
            rows = slice(y, min(height, y + 128))
            for edge in MATRIX_EDGES:
                changed_axis, _, fixed_mode, left_state, right_state = edge
                left, right = arrays[left_state][rows], arrays[right_state][rows]
                # Keep the difference in uint16; max-min cannot underflow.
                delta = np.maximum(left, right)
                delta -= np.minimum(left, right)
                counts = results[changed_axis + fixed_mode]
                counts[0] += int(np.count_nonzero(delta.any(axis=2)))
                counts[1] += int(delta.sum(dtype=np.uint64))
    finally:
        for array in arrays.values():
            mapping = getattr(array, "_mmap", None)
            if mapping is not None:
                mapping.close()

    for changed_axis, fixed_axis, fixed_mode, _, _ in MATRIX_EDGES:
        changed, total = results[changed_axis + fixed_mode]
        mae = total / (3 * pixels)
        status = "identical" if changed == 0 else "changed"
        print(f"{base} {width}x{height} edge={changed_axis}({fixed_axis}={fixed_mode}) "
              f"changed={changed}/{pixels} RGB_MAE={mae:.6f} status={status}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--matrix", action="store_true",
                        help="compare the four distortion/CA uint16 TIFFs")
    parser.add_argument("base", nargs="+", type=Path)
    args = parser.parse_args()
    compare_base = compare_matrix if args.matrix else compare
    for stem in args.base:
        compare_base(stem)
