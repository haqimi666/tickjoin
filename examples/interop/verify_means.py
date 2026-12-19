"""Compare exact sums and binary64 encodings against independent fractions."""
from fractions import Fraction
from pathlib import Path
import struct
import subprocess
import sys


def check(target):
    result = subprocess.run(
        ["moon", "run", "ratios", "--target", target, "--release"],
        cwd=Path(__file__).resolve().parent,
        text=True,
        capture_output=True,
        encoding="utf-8",
    )
    if result.returncode:
        raise RuntimeError(result.stderr)
    lines = result.stdout.splitlines()
    assert len(lines) == 8192
    for line in lines:
        start, cut, stop, a, b, total, width, bits = map(int, line.split())
        expected = (cut - start) * a + (stop - cut) * b
        fraction = Fraction(expected, stop - start)
        reference = int.from_bytes(struct.pack(">d", float(fraction)), "big")
        if (total, width, bits) != (expected, stop - start, reference):
            raise AssertionError((line, expected, reference))
    print(f"{target} verified {len(lines)} exact integrals and binary64 means")


if __name__ == "__main__":
    for backend in sys.argv[1:] or ["wasm-gc", "js"]:
        check(backend)
