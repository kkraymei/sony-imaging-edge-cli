"""Read-only audit of local Sony MPF fixtures and paired Photoshop exports.
Run from the IEDT root. With no arguments, use .test/render2 and check the
optional .test/mpf-check experiment. With paths, inspect only those files.
"""
from pathlib import Path
from io import BytesIO
import sys

import numpy as np
from PIL import Image


def small(im):
    return np.asarray(im.resize((240, 160), Image.Resampling.LANCZOS), dtype=float)


def audit(path):
    with Image.open(path) as im:
        print(path, im.format, im.size, "orientation", im.getexif().get(274, 1))
        if im.format != "MPO":
            return
        entries = im.mpinfo[45058]
        for number, entry in enumerate(entries):
            im.seek(number)
            print(number, entry["Attribute"]["MPType"], im.size, entry["Size"])
        if len(entries) != 2 or not entries[1]["Attribute"]["MPType"].startswith("Large Thumbnail"):
            return
    data = path.read_bytes()
    start = data.index(b"MPF\0") + 4 + entries[1]["DataOffset"]
    with Image.open(path) as primary, Image.open(BytesIO(data[start:start+entries[1]["Size"]])) as preview:
        a, b = small(primary), small(preview)
        print("RGB MAE", np.abs(a-b).mean(), "correlation", np.corrcoef(a.ravel(), b.ravel())[0, 1])


def compare(left, right):
    with Image.open(left) as a, Image.open(right) as b:
        assert a.size == b.size and a.mode == b.mode == "RGB"
        diff = np.abs(np.asarray(a, dtype=np.int16) - np.asarray(b, dtype=np.int16))
        print(left, right, a.size, "changed pixels", np.any(diff, axis=2).sum(), "max", diff.max())
        assert not diff.any()


if __name__ == "__main__":
    root = Path(".test/mpf-check")
    for path in map(Path, sys.argv[1:] or [".test/render2/A.jpg", ".test/render2/B.jpg"]):
        audit(path)
        if len(sys.argv) == 1 and (root/"result.json").exists():
            for folder in ("in", "out"):
                compare(root/folder/path.name, root/folder/(path.stem+"-single.jpg"))
            compare(root/"out"/path.name, Path(".test/web2")/path.name)
