#!/usr/bin/env python3
"""Check that two Cargo.lock files differ only in the versions of workspace crates.

usage: cocalc-lock-diff.py OLD_CARGO_LOCK NEW_CARGO_LOCK

Both files are parsed into [[package]] entries. The two must list the same packages (by name, in the same
order). A package may differ only in its "version", and only if it has no "source" (a workspace crate); its
dependencies, checksum and every other key must be equal. Anything else exits 1. Prints the changed count.
"""
import sys
import tomllib


def packages(path):
    with open(path, "rb") as f:
        lock = tomllib.load(f)
    return lock.get("version"), lock["package"]


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    old_version, old = packages(sys.argv[1])
    new_version, new = packages(sys.argv[2])
    if old_version != new_version:
        sys.exit(f"LOCK FAIL: lockfile format version {old_version} -> {new_version}")
    if [p["name"] for p in old] != [p["name"] for p in new]:
        sys.exit("LOCK FAIL: the package lists differ")
    changed = 0
    for a, b in zip(old, new):
        if a == b:
            continue
        if "source" in a or "source" in b:
            sys.exit(f"LOCK FAIL: third-party package {a['name']} changed")
        rest_a = {k: v for k, v in a.items() if k != "version"}
        rest_b = {k: v for k, v in b.items() if k != "version"}
        if rest_a != rest_b:
            sys.exit(f"LOCK FAIL: workspace package {a['name']} changed more than its version")
        changed += 1
    print(f"Cargo.lock: only workspace crate versions differ ({changed} packages)")


if __name__ == "__main__":
    main()
