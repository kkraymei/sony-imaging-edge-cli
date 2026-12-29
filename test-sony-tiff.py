"""Offline regression for the real TIFF checker CLI. No source photos needed."""
from pathlib import Path
import subprocess
import sys
from tempfile import TemporaryDirectory

import numpy as np
from PIL import ImageCms
import tifffile

checker = Path(__file__).with_name("check-sony-tiff.py")


def fixture(path, dtype="u2", profile=None):
    width = 66000 // (3 * np.dtype(dtype).itemsize)
    pixels = np.arange(3 * width * 3).astype(dtype).reshape(3, width, 3)
    tifffile.imwrite(path, pixels, photometric="rgb", rowsperstrip=1,
                     resolution=(350, 350), datetime=True, iccprofile=profile,
                     extratags=[(254, "I", 1, 0, False), (271, "s", 0, "SONY", False),
                                (272, "s", 0, "fixture", False)])
    np.testing.assert_array_equal(tifffile.imread(path), pixels)


def run(path, error=None, *options):
    result = subprocess.run([sys.executable, "-B", checker, *options, path],
                            capture_output=True, text=True)
    if result.returncode != int(error is not None) or (error and error not in result.stderr):
        raise RuntimeError(f"{path.name}: expected {error!r}, got {result.stdout} {result.stderr}")
    print("PASS", path.name, error or "accepted")


def main(root):
    rgb = ImageCms.ImageCmsProfile(ImageCms.createProfile("sRGB")).tobytes()
    ref = root / "rgb.icc"
    ref.write_bytes(rgb)
    strict = ("--bits", "16", "--expected-icc", ref)
    good = root / "rgb16.tif"
    fixture(good, profile=rgb)
    run(good, None, *strict)
    low = root / "rgb8.tif"
    fixture(low, "u1", rgb)
    run(low, "expected 16 bits, found 8", *strict)
    run(low, None, "--bits", "8")
    run(low)
    signed = root / "signed.tif"
    fixture(signed, "i2", rgb)
    run(signed, "expected unsigned samples", *strict)
    missing = root / "untagged.tif"
    fixture(missing)
    run(missing, "missing ICC profile", *strict)
    run(missing, None, "--bits", "16")
    wrong = root / "wrong-profile.tif"
    fixture(wrong, profile=ImageCms.ImageCmsProfile(ImageCms.createProfile("LAB")).tobytes())
    run(wrong, "ICC profile mismatch", *strict)
    for name, code, value, error in [
        ("mixed", 258, (16, 8, 16), "unexpected bits"),
        ("color", 262, 6, "0106 value"),
        ("planar", 284, 2, "011C value"),
    ]:
        path = root / (name + ".tif")
        path.write_bytes(good.read_bytes())
        with tifffile.TiffFile(path, mode="r+b") as tif:
            tif.pages[0].tags[code].overwrite(value)
        run(path, error, *strict)
    short = root / "truncated.tif"
    short.write_bytes(good.read_bytes()[:-1])
    run(short, "out-of-bounds strips", *strict)


if __name__ == "__main__":
    with TemporaryDirectory() as directory:
        main(Path(directory))
