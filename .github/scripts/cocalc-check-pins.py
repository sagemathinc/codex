#!/usr/bin/env python3
"""Compare a CoCalc Codex release manifest, and optionally a build, with cocalc-ai's install.ts pins.

usage: cocalc-check-pins.py MANIFEST.json INSTALL_TS [BUILT_SHA256SUMS [--require-built-match ARCH]]

install.ts pins two sha256s per (arch, binary): the .xz archive (CODEX_RELEASE_SHA256) and the
executable (CODEX_BINARY_SHA256). All 2 x 3 x 2 = 12 must be present exactly once and equal the manifest;
otherwise exit 1.
BUILT_SHA256SUMS (a build's SHA256SUMS) is compared with the same pins and reported per file.
--require-built-match ARCH makes that comparison a gate for ARCH: the build must contain exactly the 6
pinned files of ARCH (3 binaries, each executable and .xz) and every one must equal its pin; any absent,
extra or different file exits 1. Without it the build comparison is informational.
"""
import json
import re
import sys

ARCHES = ("x64", "arm64")
BINARIES = ("codex", "codex-code-mode-host", "bwrap")
KINDS = ("binary", "archive")


def fail(msg):
    print(f"PINS FAIL: {msg}")
    sys.exit(1)


def install_ts_pins(text):
    pins = {}
    for table, kind in (("CODEX_RELEASE_SHA256", "archive"), ("CODEX_BINARY_SHA256", "binary")):
        declared = len(re.findall(r"\b" + table + r"\b\s*[:=]", text))
        if declared != 1:
            fail(f"install.ts: expected exactly one {table} declaration, found {declared}")
        found = re.findall(r"^const " + table + r": [^=]*= \{\n(.*?)\n\};$", text, re.S | re.M)
        if len(found) != 1:
            fail(f"install.ts: the {table} table is not in the expected form")
        body = found[0]
        for arch in ARCHES:
            blocks = re.findall(r"^  " + arch + r": \{\n(.*?)\n  \},$", body, re.S | re.M)
            if len(blocks) != 1:
                fail(f"install.ts: expected exactly one {table}.{arch}, found {len(blocks)}")
            entries = re.findall(r'^\s+(?:"([a-z-]+)"|([a-z]+)):\s*\n?\s*"([0-9a-f]{64})",$', blocks[0], re.M)
            names = [a or b for a, b, _ in entries]
            if sorted(names) != sorted(BINARIES):
                fail(f"install.ts: {table}.{arch} names {sorted(names)} are not exactly {sorted(BINARIES)}")
            for (a, b, digest) in entries:
                pins[(arch, a or b, kind)] = digest
    if len(pins) != 12:
        fail(f"install.ts: {len(pins)} pins, expected 12")
    return pins


def manifest_values(manifest):
    values = {}
    for arch in ARCHES:
        for binary in BINARIES:
            entry = manifest["targets"][arch]["binaries"][binary]
            values[(arch, binary, "binary")] = entry["sha256"]
            values[(arch, binary, "archive")] = entry["archive_sha256"]
    return values


def built_values(path, version):
    values, unknown = {}, []
    names = {}
    for arch in ARCHES:
        for binary in BINARIES:
            base = f"{binary}-v{version}-linux-{arch}"
            names[base] = (arch, binary, "binary")
            names[base + ".xz"] = (arch, binary, "archive")
    for line in open(path, encoding="ascii"):
        parts = line.split()
        if len(parts) != 2 or not re.fullmatch(r"[0-9a-f]{64}", parts[0]):
            fail(f"malformed SHA256SUMS line: {line.strip()}")
        digest, name = parts[0], parts[1].lstrip("*").split("/")[-1]
        key = names.get(name)
        if key is None:
            unknown.append(name)
        elif key in values:
            fail(f"SHA256SUMS lists {name} twice")
        else:
            values[key] = digest
    return values, unknown


def main():
    args = sys.argv[1:]
    require = None
    if "--require-built-match" in args:
        i = args.index("--require-built-match")
        if i + 1 >= len(args) or args[i + 1] not in ARCHES:
            fail("--require-built-match needs ARCH (x64 or arm64)")
        require = args[i + 1]
        del args[i:i + 2]
    if len(args) not in (2, 3) or (require and len(args) != 3):
        sys.exit(__doc__)
    manifest = json.load(open(args[0], encoding="utf-8"))
    pins = install_ts_pins(open(args[1], encoding="utf-8").read())
    values = manifest_values(manifest)
    bad = 0
    print(f"manifest {manifest['version']} vs install.ts pins:")
    for key in sorted(pins):
        same = values.get(key) == pins[key]
        bad += not same
        print(f"  {'MATCH    ' if same else 'MISMATCH '} {key[0]:5} {key[1]:20} {key[2]:7} {pins[key]}")
    print(f"manifest-to-pins: {12 - bad} of 12 equal")
    if bad:
        fail("the release manifest does not equal the install.ts pins")
    if len(args) == 3:
        built, unknown = built_values(args[2], manifest["version"])
        print(f"this build vs install.ts pins ({'GATE for ' + require if require else 'informational'}):")
        for key in sorted(built):
            print(f"  {'MATCH    ' if built[key] == pins[key] else 'DIFFERENT'} {key[0]:5} {key[1]:20} {key[2]:7} {built[key]}")
        for name in unknown:
            print(f"  UNKNOWN   {name}")
        if require:
            want = {k for k in pins if k[0] == require}
            if unknown:
                fail(f"the build has files that are not pinned: {unknown}")
            if set(built) != want:
                fail(f"the build has {len(built)} pinned files, expected exactly the {len(want)} of {require}")
            diff = [k for k in want if built[k] != pins[k]]
            if diff:
                fail(f"{len(diff)} of {len(want)} built files differ from the {require} pins")
            print(f"built-to-pins ({require}): {len(want)} of {len(want)} equal")


if __name__ == "__main__":
    main()
