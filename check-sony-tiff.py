"""Check historical Edit RGB TIFF layout without decoding pixels."""
import argparse
import json
from pathlib import Path

import numpy as np
import tifffile

spec = json.loads((Path(__file__).parent / "sony-tiff-spec.json").read_text())


def check(path, bits_required=None, expected_icc=None):
    errors = []
    with tifffile.TiffFile(path) as tif:
        page = tif.pages[0]
        tags = page.tags
        for key, (_, dtype, value) in spec["ifd0"].items():
            tag = tags.get(int(key, 16))
            if tag is None:
                if key not in spec["optionalIfd0"]:
                    errors.append(f"missing {key}")
                continue
            if tag.dtype.name != dtype:
                errors.append(f"{key} type {tag.dtype.name}")
            if isinstance(value, list):
                value = tuple(value)
            if not isinstance(value, str) and tag.value != value:
                errors.append(f"{key} value {tag.value}")
        bits = tags[258].value
        if bits not in ((8,) * 3, (16,) * 3):
            raise ValueError(f"unexpected bits {bits}")
        if bits_required and bits[0] != bits_required:
            errors.append(f"expected {bits_required} bits, found {bits[0]}")
        if 339 in tags and not all(v == 1 for v in np.atleast_1d(tags[339].value)):
            errors.append("expected unsigned samples")
        if expected_icc is not None:
            if 34675 not in tags:
                errors.append("missing ICC profile")
            elif tags[34675].value != expected_icc:
                errors.append("ICC profile mismatch")
        stride = page.imagewidth * sum(bits) // 8
        rows = max(1, 65536 // stride)
        if page.rowsperstrip != rows:
            errors.append(f"expected {rows} rows per strip")
        sizes = tuple(stride * min(rows, page.imagelength - y)
                      for y in range(0, page.imagelength, rows))
        if page.databytecounts != sizes or len(page.dataoffsets) != len(sizes):
            errors.append("strip counts")
        end = 0
        length = path.stat().st_size
        for offset, size in sorted(zip(page.dataoffsets, page.databytecounts)):
            if offset < end or offset + size > length:
                errors.append("overlapping or out-of-bounds strips")
                break
            end = offset + size
        if 274 in tags and tags[274].value not in spec["orientation"]["indices0to3"]:
            errors.append("orientation outside table")
        if errors:
            raise ValueError(", ".join(errors))
        print(path.name, page.shape, bits[0], rows, len(sizes), tags[305].value)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bits", type=int, choices=(8, 16), help="require this depth per channel")
    parser.add_argument("--expected-icc", type=Path, help="require byte-identical embedded ICC")
    parser.add_argument("files", nargs="+", type=Path)
    args = parser.parse_args()
    icc = args.expected_icc.read_bytes() if args.expected_icc else None
    for file in args.files:
        try:
            check(file, args.bits, icc)
        except Exception as exc:
            raise SystemExit(f"{file}: {exc}") from exc
