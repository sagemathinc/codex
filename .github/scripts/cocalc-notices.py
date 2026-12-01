#!/usr/bin/env python3
"""Write the notice set that ships next to the CoCalc Codex binaries. Fails closed.

usage: cocalc-notices.py METADATA.json TARGET SRC OUT_DIR SOURCE_COMMIT UPSTREAM_COMMIT [--native SPEC]...

METADATA.json: `cargo metadata --locked --format-version 1 --filter-platform TARGET` for SRC/codex-rs, taken
after the build, so every crate's source directory (its manifest_path) is present.
--native NAME|VERSION|LICENSE|FILE[,FILE...]: a component linked into the binaries that is not a Rust crate
(e.g. musl, OpenSSL, libcap, bubblewrap); every FILE must exist and be non-empty.

Writes into OUT_DIR:
  LICENSE              upstream Apache-2.0 text (SRC/LICENSE)
  NOTICE               upstream NOTICE, unchanged (SRC/NOTICE)
  LICENSE-bubblewrap   the vendored bubblewrap's license (the bwrap binary)
  MODIFICATIONS        the changes from upstream: commits, changed files, the diff's sha256
  SOURCE               where the exact corresponding source is
  THIRD-PARTY-NOTICES  for every crate linked into codex, codex-code-mode-host or bwrap for TARGET (normal
                       dependencies only; build-only crates are not linked) and every --native component: name,
                       version, source, license expression, the license used when the expression offers a
                       choice, and the FULL text of every license, copying, copyright and NOTICE file the crate
                       ships, verbatim.
Exits 1, writing nothing, if any third-party crate or native component has no readable license file, or a crate
has neither a license expression nor a license file.
"""
import hashlib
import json
import os
import re
import subprocess
import sys

ROOTS = ("codex-cli", "codex-code-mode-host", "codex-bwrap")
LICENSE_FILE = re.compile(r"^(licen[cs]e|copying|copyright|notice|unlicense|authors)([-._].*)?$", re.I)
# when a crate offers a choice ("A OR B"), the license used is the first of these that is offered
PREFERENCE = ("MIT", "Apache-2.0", "BSD-3-Clause", "BSD-2-Clause", "ISC", "Zlib", "Unicode-3.0", "Unicode-DFS-2016",
              "BSL-1.0", "MPL-2.0", "CC0-1.0", "Unlicense")


def git(src, *args):
    return subprocess.run(["git", "-C", src, *args], check=True, capture_output=True).stdout


def read_text(path):
    with open(path, "rb") as f:
        data = f.read()
    if not data.strip():
        raise ValueError(f"empty file {path}")
    return data.decode("utf-8", errors="replace")


def license_files(directory, declared):
    files = []
    for name in sorted(os.listdir(directory)):
        p = os.path.join(directory, name)
        if os.path.isfile(p) and LICENSE_FILE.match(name):
            files.append(p)
    if declared:
        p = os.path.normpath(os.path.join(directory, declared))
        if os.path.isfile(p) and p not in files:
            files.append(p)
    return files


def election(expression):
    if not expression:
        return None
    expr = expression.replace("/", " OR ")
    if " AND " in expr or " WITH " in expr or "(" in expr:
        return f"all of: {expression}"
    choices = [c.strip() for c in expr.split(" OR ")]
    if len(choices) == 1:
        return choices[0]
    for want in PREFERENCE:
        if want in choices:
            return want
    return choices[0]


def shipped_packages(meta):
    by_id = {p["id"]: p for p in meta["packages"]}
    nodes = {n["id"]: n for n in meta["resolve"]["nodes"]}
    todo = [p["id"] for p in meta["packages"] if p["name"] in ROOTS and p["source"] is None]
    if sorted(by_id[i]["name"] for i in todo) != sorted(ROOTS):
        raise SystemExit(f"NOTICES FAIL: root crates not all found: {sorted(by_id[i]['name'] for i in todo)}")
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


def parse_native(spec):
    parts = spec.split("|")
    if len(parts) != 4:
        raise SystemExit(f"NOTICES FAIL: --native needs NAME|VERSION|LICENSE|FILE[,FILE]: {spec}")
    name, version, lic, files = parts
    return name, version, lic, files.split(",")


def main():
    args = sys.argv[1:]
    natives = []
    while "--native" in args:
        i = args.index("--native")
        natives.append(parse_native(args[i + 1]))
        del args[i:i + 2]
    if len(args) != 6:
        sys.exit(__doc__)
    meta_path, target, src, out, source_commit, upstream_commit = args
    with open(meta_path, encoding="utf-8") as f:
        meta = json.load(f)

    problems, sections = [], []
    packages = shipped_packages(meta)
    third = [p for p in packages if p["source"] is not None]
    for p in third:
        directory = os.path.dirname(p["manifest_path"])
        files = license_files(directory, p.get("license_file"))
        if not files:
            problems.append(f"{p['name']} {p['version']}: no license file in {directory}")
            continue
        if not p.get("license") and not p.get("license_file"):
            problems.append(f"{p['name']} {p['version']}: no license expression or license file declared")
        texts = []
        for path in files:
            try:
                texts.append((os.path.basename(path), read_text(path)))
            except (OSError, ValueError) as e:
                problems.append(f"{p['name']} {p['version']}: {e}")
        sections.append((f"{p['name']} {p['version']}", p.get("repository") or p["source"], p.get("license") or "see the files below",
                         election(p.get("license")) or "see the files below", texts))
    for name, version, lic, files in natives:
        texts = []
        for path in files:
            try:
                texts.append((os.path.basename(path), read_text(path)))
            except (OSError, ValueError) as e:
                problems.append(f"{name} {version}: {e}")
        sections.append((f"{name} {version}", "linked into the binaries (not a Rust crate)", lic, election(lic), texts))
    if problems:
        for line in problems:
            print(f"NOTICES FAIL: {line}")
        sys.exit(1)

    os.makedirs(out, exist_ok=True)
    for src_name, out_name in (("LICENSE", "LICENSE"), ("NOTICE", "NOTICE"), ("codex-rs/vendor/bubblewrap/COPYING", "LICENSE-bubblewrap")):
        with open(os.path.join(out, out_name), "w", encoding="utf-8") as f:
            f.write(read_text(os.path.join(src, src_name)))

    diff = git(src, "diff", "--no-renames", upstream_commit, source_commit)
    with open(os.path.join(out, "MODIFICATIONS"), "w", encoding="utf-8") as f:
        f.write("These binaries are a modified version of OpenAI Codex (Apache-2.0), changed by Sagemath, Inc.\n")
        f.write(f"Upstream: https://github.com/openai/codex commit {upstream_commit} (tag rust-v0.159.2).\n")
        f.write(f"Modified source: https://github.com/sagemathinc/codex commit {source_commit}.\n")
        f.write(f"The complete change is `git diff --no-renames {upstream_commit} {source_commit}` (sha256 {hashlib.sha256(diff).hexdigest()}).\n\n")
        f.write("Commits:\n")
        f.write(git(src, "log", "--format=  %H %s", f"{upstream_commit}..{source_commit}").decode())
        f.write("\nChanged files:\n")
        f.write("".join(f"  {p}\n" for p in git(src, "diff", "--no-renames", "--name-only", upstream_commit, source_commit).decode().split()))
    with open(os.path.join(out, "SOURCE"), "w", encoding="utf-8") as f:
        f.write("The complete corresponding source of these binaries is https://github.com/sagemathinc/codex at commit\n"
                f"{source_commit}, including the bubblewrap source in codex-rs/vendor/bubblewrap (the bwrap binary).\n"
                f"The binaries for {target} were built with .github/scripts/build-cocalc-linux.sh at that commit.\n")
    with open(os.path.join(out, "THIRD-PARTY-NOTICES"), "w", encoding="utf-8") as f:
        f.write(f"Third-party components in the CoCalc Codex binaries for {target} (source commit {source_commit}).\n")
        f.write(f"Rust crates: the {len(third)} third-party crates linked into codex, codex-code-mode-host and bwrap,\n")
        f.write("from `cargo metadata --locked` at that commit; the texts are the license files each crate ships.\n")
        f.write("Where a crate offers a choice of licenses, \"used\" names the license under which it is distributed here.\n")
        for title, where, lic, used, texts in sections:
            f.write("\n" + "=" * 78 + f"\n{title}\nsource: {where}\nlicense: {lic}\nused: {used}\n")
            for name, text in texts:
                f.write(f"\n----- {name} -----\n{text.rstrip()}\n")
    print(f"notices: {len(third)} third-party crates, {len(natives)} native components, all with license texts")


if __name__ == "__main__":
    main()
