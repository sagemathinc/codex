#!/usr/bin/env python3
"""Write the notice set that ships next to the CoCalc Codex binaries.

usage: cocalc-notices.py METADATA.json TARGET SRC OUT_DIR SOURCE_COMMIT UPSTREAM_COMMIT

METADATA.json is `cargo metadata --locked --format-version 1 --filter-platform TARGET` for codex-rs.
Writes into OUT_DIR:
  LICENSE              upstream Apache-2.0 text (SRC/LICENSE)
  NOTICE               upstream NOTICE, unchanged (SRC/NOTICE)
  LICENSE-bubblewrap   LGPL-2.0 text of the vendored bubblewrap (the bwrap binary)
  MODIFICATIONS        the CoCalc commits over upstream, the changed files and the diff sha256
  SOURCE               where the exact corresponding source is
  THIRD-PARTY-NOTICES  every crate linked into codex, codex-code-mode-host or bwrap for TARGET
                       (normal dependencies only; build-only crates do not ship), with its license
                       and source, plus the non-Rust components linked statically
"""
import json
import os
import shutil
import subprocess
import sys

ROOTS = ("codex-cli", "codex-code-mode-host", "codex-bwrap")
STATIC_COMPONENTS = (
    ("musl libc", "MIT", "https://musl.libc.org/"),
    ("OpenSSL (musl build via upstream install-musl-build-tools.sh)", "Apache-2.0", "https://www.openssl.org/"),
    ("libcap (built by install-musl-build-tools.sh, sha256-pinned tarball)", "BSD-3-Clause OR GPL-2.0-only", "https://sites.google.com/site/fullycapable/"),
    ("V8 (rusty_v8 prebuilt archive resolved by scripts/codex_package/v8.py)", "BSD-3-Clause", "https://v8.dev/"),
    ("bubblewrap (codex-rs/vendor/bubblewrap, the bwrap binary)", "LGPL-2.0-or-later", "https://github.com/containers/bubblewrap"),
)


def git(src, *args):
    return subprocess.run(["git", "-C", src, *args], check=True, capture_output=True, text=True).stdout


def shipped_packages(meta):
    by_id = {p["id"]: p for p in meta["packages"]}
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    todo = [p["id"] for p in meta["packages"] if p["name"] in ROOTS and p["source"] is None]
    if len(todo) != len(ROOTS):
        sys.exit(f"root crates not all found: {sorted(by_id[i]['name'] for i in todo)}")
    seen = set()
    while todo:
        pid = todo.pop()
        if pid in seen:
            continue
        seen.add(pid)
        for dep in nodes[pid]["deps"]:
            if any(k["kind"] is None for k in dep["dep_kinds"]):
                todo.append(dep["pkg"])
    return sorted((by_id[i] for i in seen), key=lambda p: (p["name"], p["version"]))


def main():
    if len(sys.argv) != 7:
        sys.exit(__doc__)
    meta_path, target, src, out, source_commit, upstream_commit = sys.argv[1:]
    meta = json.load(open(meta_path, encoding="utf-8"))
    os.makedirs(out, exist_ok=True)
    shutil.copyfile(os.path.join(src, "LICENSE"), os.path.join(out, "LICENSE"))
    shutil.copyfile(os.path.join(src, "NOTICE"), os.path.join(out, "NOTICE"))
    shutil.copyfile(os.path.join(src, "codex-rs/vendor/bubblewrap/COPYING"), os.path.join(out, "LICENSE-bubblewrap"))

    diff_sha = subprocess.run(
        f"git -C '{src}' diff {upstream_commit} {source_commit} | sha256sum",
        shell=True, check=True, capture_output=True, text=True).stdout.split()[0]
    with open(os.path.join(out, "MODIFICATIONS"), "w", encoding="utf-8") as f:
        f.write("This is a modified version of OpenAI Codex (Apache-2.0), changed by Sagemath, Inc. (CoCalc).\n")
        f.write(f"Upstream: https://github.com/openai/codex commit {upstream_commit} (tag rust-v0.159.2).\n")
        f.write(f"Modified source: https://github.com/sagemathinc/codex commit {source_commit}.\n")
        f.write(f"Diff from upstream (git diff {upstream_commit[:12]} {source_commit[:12]}): sha256 {diff_sha}\n\nCommits:\n")
        f.write(git(src, "log", "--format=  %H %s", f"{upstream_commit}..{source_commit}"))
        f.write("\nChanged files:\n")
        f.write("".join(f"  {p}\n" for p in git(src, "diff", "--name-only", upstream_commit, source_commit).split()))
    with open(os.path.join(out, "SOURCE"), "w", encoding="utf-8") as f:
        f.write(f"The complete corresponding source of these binaries, including the LGPL bubblewrap in\n"
                f"codex-rs/vendor/bubblewrap, is https://github.com/sagemathinc/codex at commit {source_commit}.\n"
                f"Build recipe: .github/scripts/build-cocalc-linux.sh at that commit, target {target}.\n")

    packages = shipped_packages(meta)
    missing = [p for p in packages if not p.get("license") and not p.get("license_file")]
    with open(os.path.join(out, "THIRD-PARTY-NOTICES"), "w", encoding="utf-8") as f:
        f.write(f"Third-party components in the CoCalc Codex binaries for {target} (source {source_commit}).\n")
        f.write("Each component's full license text is in its source package at the listed location.\n\n")
        f.write("Statically linked non-Rust components:\n")
        for name, lic, url in STATIC_COMPONENTS:
            f.write(f"  {name}\n    license: {lic}\n    source: {url}\n")
        f.write(f"\nRust crates ({len(packages)}):\n")
        for p in packages:
            lic = p.get("license") or f"see {p.get('license_file')}"
            where = p.get("repository") or (p["source"] or "this repository")
            f.write(f"  {p['name']} {p['version']}\n    license: {lic}\n    source: {where}\n")
    print(f"notices: {len(packages)} crates, {len(missing)} without a license field")
    for p in missing:
        print(f"  NO LICENSE FIELD: {p['name']} {p['version']}")


if __name__ == "__main__":
    main()
