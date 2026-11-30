#!/usr/bin/env python3
"""Compare a CoCalc Codex release manifest with the consumer pins in cocalc-ai's install.ts.

usage: cocalc-check-pins.py MANIFEST.json INSTALL_TS [BUILT_SHA256SUMS]

install.ts pins two sha256s per (arch, binary): the .xz archive (CODEX_RELEASE_SHA256) and the
executable (CODEX_BINARY_SHA256). Every one of the 2 x 3 x 2 = 12 values must equal the manifest.
With BUILT_SHA256SUMS (this build's SHA256SUMS), the built files are compared with the same pins
and reported per file as MATCH / DIFFERENT; that report is informational (exit status only covers
the manifest-to-pin check), because a rebuild in a new mode is not expected to match.
"""
import json
import re
import sys

ARCHES = ("x64", "arm64")
BINARIES = ("codex", "codex-code-mode-host", "bwrap")


def install_ts_pins(text):
    pins = {}
    for table, kind in (("CODEX_RELEASE_SHA256", "archive"), ("CODEX_BINARY_SHA256", "binary")):
        m = re.search(table + r"[^=]*=\s*\{(.*?)\n\};", text, re.S)
        if not m:
            sys.exit(f"install.ts: table {table} not found")
        body = m.group(1)
        for arch in ARCHES:
            a = re.search(r"\b" + arch + r":\s*\{(.*?)\}", body, re.S)
            if not a:
                sys.exit(f"install.ts: {table}.{arch} not found")
            for binary in BINARIES:
                key = re.escape(binary)
                b = re.search(r'(?:"' + key + r'"|\b' + key + r'\b)\s*:\s*"([0-9a-f]{64})"', a.group(1))
                if not b:
                    sys.exit(f"install.ts: {table}.{arch}.{binary} not found")
                pins[(arch, binary, kind)] = b.group(1)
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
    values = {}
    for line in open(path, encoding="ascii"):
        digest, name = line.split()
        for arch in ARCHES:
            for binary in BINARIES:
                base = f"{binary}-v{version}-linux-{arch}"
                if name.endswith(base):
                    values[(arch, binary, "binary")] = digest
                elif name.endswith(base + ".xz"):
                    values[(arch, binary, "archive")] = digest
    return values


def main():
    if len(sys.argv) not in (3, 4):
        sys.exit(__doc__)
    manifest = json.load(open(sys.argv[1], encoding="utf-8"))
    pins = install_ts_pins(open(sys.argv[2], encoding="utf-8").read())
    values = manifest_values(manifest)
    bad = 0
    print(f"manifest {manifest['version']} vs install.ts pins:")
    for key in sorted(pins):
        same = values.get(key) == pins[key]
        bad += not same
        print(f"  {'MATCH    ' if same else 'MISMATCH '} {key[0]:5} {key[1]:20} {key[2]:7} {pins[key]}")
    print(f"manifest-to-pins: {12 - bad} of 12 equal")
    if len(sys.argv) == 4:
        built = built_values(sys.argv[3], manifest["version"])
        print("this build vs install.ts pins (informational):")
        for key in sorted(pins):
            if key in built:
                print(f"  {'MATCH    ' if built[key] == pins[key] else 'DIFFERENT'} {key[0]:5} {key[1]:20} {key[2]:7} {built[key]}")
    sys.exit(1 if bad else 0)


if __name__ == "__main__":
    main()
