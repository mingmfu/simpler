"""Replay the extracted predicate semantics against an exported AICPU kernel."""

import ctypes
import itertools
from pathlib import Path
import subprocess
import sys


class Address(ctypes.Structure):
    _fields_ = [("addr", ctypes.c_uint64), ("valid", ctypes.c_uint64)]


def inputs():
    maximum = 2**64 - 1
    yield from itertools.product(range(9), (0, 1, 2, 4, 8, 16), (0, 1, 2, 4, 8, 16),
                                 (0, 16), (0, 2), (0, 2), (0, 2, 3))
    for width in (1, 2, 4, 8):
        for base, start, offset in itertools.product(
            (0, 1, maximum - width, maximum - width + 1, maximum),
            (0, 1, maximum // width, maximum // width + 1 if width > 1 else maximum),
            (0, 1, maximum - 1),
        ):
            yield (1, width, width, base, start, offset, maximum)


def run(library, oracle=None):
    fn = ctypes.CDLL(str(Path(library).resolve())).simpler_graph_predicate_address
    fn.argtypes = [ctypes.c_uint8] * 2 + [ctypes.c_uint64] * 5
    fn.restype = Address
    rows = list(inputs())
    actual = []
    for row in rows:
        op, declared, width, base, start, offset, extent = row
        output = fn(*row)
        address = base + (start + offset) * width
        valid = (1 <= op <= 6 and declared == width and width in (1, 2, 4, 8)
                 and offset < extent and address + width - 1 < 2**64)
        expected = (int(valid), address if valid else 0)
        if (output.valid, output.addr) != expected:
            raise AssertionError((row, output.valid, output.addr, expected))
        actual.append(f"{output.valid} {output.addr}")
    if oracle:
        data = "".join(" ".join(map(str, row)) + "\n" for row in rows)
        reference = subprocess.run([oracle], input=data, text=True, capture_output=True, check=True)
        if actual != reference.stdout.splitlines():
            raise AssertionError("extracted oracle disagrees")
    print(f"{len(rows)} predicate resolutions matched")


if __name__ == "__main__":
    run(*sys.argv[1:])
