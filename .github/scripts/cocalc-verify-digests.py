#!/usr/bin/env python3
"""Verify files against sha256 digests pinned by the caller, BEFORE the files are used.

usage: cocalc-verify-digests.py LABEL PATH SHA256 [PATH SHA256 ...]

Every PATH must be a regular file (not a symlink) whose sha256 equals its pinned SHA256 (64 lowercase hex).
Any missing file, symlink, malformed digest or mismatch exits 1 and names it; nothing is "fixed".
"""
import hashlib
import os
import re
import sys


def main():
    if len(sys.argv) < 4 or (len(sys.argv) - 2) % 2:
        sys.exit(__doc__)
    label, pairs = sys.argv[1], sys.argv[2:]
    bad = 0
    for path, want in zip(pairs[0::2], pairs[1::2]):
        if not re.fullmatch(r"[0-9a-f]{64}", want):
            print(f"DIGEST FAIL ({label}): the pinned digest for {path} is not 64 lowercase hex")
            bad += 1
            continue
        if os.path.islink(path) or not os.path.isfile(path):
            print(f"DIGEST FAIL ({label}): {path} is missing or not a regular file")
            bad += 1
            continue
        h = hashlib.sha256()
        with open(path, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        got = h.hexdigest()
        if got != want:
            print(f"DIGEST FAIL ({label}): {path} is {got}, pinned {want}")
            bad += 1
        else:
            print(f"digest ok ({label}): {got}  {path}")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
