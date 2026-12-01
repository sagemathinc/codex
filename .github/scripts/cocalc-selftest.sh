#!/usr/bin/env bash
# Offline self-test of the CoCalc build checks: each check must pass on a good fixture and FAIL on every
# negative mutant. Needs bash, git, python3 (3.11+). No network.
#   usage: cocalc-selftest.sh
set -uo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
t="$(mktemp -d)"; trap 'rm -rf -- "$t"' EXIT
pass=0; fail=0
expect() {  # expect ok|fail LABEL -- command...
  local want="$1" label="$2"; shift 3
  if "$@" >"$t/out.txt" 2>&1; then got=ok; else got=fail; fi
  if [ "$got" = "$want" ]; then pass=$((pass + 1)); echo "ok   $label"
  else fail=$((fail + 1)); echo "FAIL $label (expected $want, got $got)"; sed 's/^/     /' "$t/out.txt" | tail -n 5; fi
}
expect_msg() {  # expect_msg LABEL MESSAGE -- command...: must FAIL, and its output must contain MESSAGE
  local label="$1" msg="$2"; shift 3
  if "$@" >"$t/out.txt" 2>&1; then got=ok; else got=fail; fi
  if [ "$got" = fail ] && grep -qF -- "$msg" "$t/out.txt"; then pass=$((pass + 1)); echo "ok   $label"
  else fail=$((fail + 1)); echo "FAIL $label (expected a failure with: $msg; got $got)"; sed 's/^/     /' "$t/out.txt" | tail -n 5; fi
}
h() { printf '%064x' "$1"; }  # a fake sha256

# ---------- cocalc-check-pins.py ----------
cat > "$t/install.ts" <<EOF

const CODEX_RELEASE_SHA256: Record<CodexArch, Record<CodexBinary, string>> = {
  x64: {
    bwrap: "$(h 1)",
    codex: "$(h 2)",
    "codex-code-mode-host":
      "$(h 3)",
  },
  arm64: {
    bwrap: "$(h 4)",
    codex: "$(h 5)",
    "codex-code-mode-host":
      "$(h 6)",
  },
};

const CODEX_BINARY_SHA256: Record<CodexArch, Record<CodexBinary, string>> = {
  x64: {
    bwrap: "$(h 11)",
    codex: "$(h 12)",
    "codex-code-mode-host":
      "$(h 13)",
  },
  arm64: {
    bwrap: "$(h 14)",
    codex: "$(h 15)",
    "codex-code-mode-host":
      "$(h 16)",
  },
};
EOF
manifest() {  # $1 = the x64 codex binary sha
  python3 -I - "$1" <<'PY'
import json, sys
def h(n): return f"{n:064x}"
arch = {"x64": (1, 2, 3, 11, 12, 13), "arm64": (4, 5, 6, 14, 15, 16)}
t = {}
for a, (ab, ac, ah, bb, bc, bh) in arch.items():
    t[a] = {"binaries": {"bwrap": {"sha256": h(bb), "archive_sha256": h(ab)},
                         "codex": {"sha256": h(bc), "archive_sha256": h(ac)},
                         "codex-code-mode-host": {"sha256": h(bh), "archive_sha256": h(ah)}}}
if sys.argv[1] != "good":
    t["x64"]["binaries"]["codex"]["sha256"] = sys.argv[1]
print(json.dumps({"version": "0.159.2", "targets": t}))
PY
}
manifest good > "$t/m-good.json"; manifest "$(h 99)" > "$t/m-bad.json"
sums() {  # x64 built files; $1 = the codex binary sha
  printf '%s  %s\n' "$(h 11)" bwrap-v0.159.2-linux-x64 "$(h 1)" bwrap-v0.159.2-linux-x64.xz "$1" codex-v0.159.2-linux-x64 \
    "$(h 2)" codex-v0.159.2-linux-x64.xz "$(h 13)" codex-code-mode-host-v0.159.2-linux-x64 "$(h 3)" codex-code-mode-host-v0.159.2-linux-x64.xz
}
sums "$(h 12)" > "$t/s-good"; sums "$(h 98)" > "$t/s-diff"
grep -v 'bwrap-v0.159.2-linux-x64.xz' "$t/s-good" > "$t/s-missing"
{ cat "$t/s-good"; printf '%s  extra-file\n' "$(h 50)"; } > "$t/s-extra"
sed 's/"codex-code-mode-host":/"codex-code-mode-host-x":/' "$t/install.ts" > "$t/install-badname.ts"
{ cat "$t/install.ts"; sed -n '/CODEX_BINARY_SHA256/,/^};/p' "$t/install.ts"; } > "$t/install-dup.ts"
P="$here/cocalc-check-pins.py"
expect ok   "pins: manifest equals the 12 pins"                  -- python3 -I "$P" "$t/m-good.json" "$t/install.ts"
expect fail "pins: a manifest value differs"                      -- python3 -I "$P" "$t/m-bad.json" "$t/install.ts"
expect fail "pins: an install.ts name is not one of the 3"        -- python3 -I "$P" "$t/m-good.json" "$t/install-badname.ts"
expect fail "pins: a pin table appears twice"                     -- python3 -I "$P" "$t/m-good.json" "$t/install-dup.ts"
expect ok   "pins: built x64 equals its 6 pins (gate)"            -- python3 -I "$P" "$t/m-good.json" "$t/install.ts" "$t/s-good" --require-built-match x64
expect fail "pins: one built file differs (gate)"                 -- python3 -I "$P" "$t/m-good.json" "$t/install.ts" "$t/s-diff" --require-built-match x64
expect fail "pins: a pinned file is missing from the build (gate)" -- python3 -I "$P" "$t/m-good.json" "$t/install.ts" "$t/s-missing" --require-built-match x64
expect fail "pins: the build has an unpinned file (gate)"         -- python3 -I "$P" "$t/m-good.json" "$t/install.ts" "$t/s-extra" --require-built-match x64
expect fail "pins: the gate for the other arch"                   -- python3 -I "$P" "$t/m-good.json" "$t/install.ts" "$t/s-good" --require-built-match arm64
expect ok   "pins: a difference is informational without the gate" -- python3 -I "$P" "$t/m-good.json" "$t/install.ts" "$t/s-diff"

# ---------- cocalc-verify-digests.py (rustup-init and the rusty_v8 inputs, before use) ----------
D="$here/cocalc-verify-digests.py"
printf 'archive bytes' > "$t/v8.a.gz"; printf 'binding bytes' > "$t/v8.rs"
da="$(sha256sum "$t/v8.a.gz" | cut -d' ' -f1)"; db="$(sha256sum "$t/v8.rs" | cut -d' ' -f1)"
expect ok   "digests: pinned files match"                -- python3 -I "$D" v8 "$t/v8.a.gz" "$da" "$t/v8.rs" "$db"
printf 'substituted archive' > "$t/v8-sub.a.gz"
expect fail "digests: a substituted archive"             -- python3 -I "$D" v8 "$t/v8-sub.a.gz" "$da" "$t/v8.rs" "$db"
expect fail "digests: a missing file"                    -- python3 -I "$D" v8 "$t/nope.a.gz" "$da"
ln -s "$t/v8.a.gz" "$t/v8-link.a.gz"
expect fail "digests: a symlink, even to the right bytes" -- python3 -I "$D" v8 "$t/v8-link.a.gz" "$da"
expect fail "digests: a malformed pinned digest"         -- python3 -I "$D" rustup-init "$t/v8.rs" "${db^^}"

# ---------- cocalc-lock-diff.py ----------
lock() {  # $1 workspace version, $2 dep version, $3 dep checksum, $4 extra package (0/1)
  cat <<EOF
version = 4

[[package]]
name = "codex-cli"
version = "$1"
dependencies = [
 "serde",
]

[[package]]
name = "serde"
version = "$2"
source = "registry+https://github.com/rust-lang/crates.io-index"
checksum = "$3"
EOF
  [ "$4" = 0 ] || printf '\n[[package]]\nname = "zzz"\nversion = "1.0.0"\nsource = "registry+https://github.com/rust-lang/crates.io-index"\nchecksum = "%s"\n' "$(h 7)"
}
lock 0.0.0 1.0.0 "$(h 1)" 0 > "$t/l-old"
lock 0.159.2 1.0.0 "$(h 1)" 0 > "$t/l-good"
lock 0.159.2 1.0.1 "$(h 1)" 0 > "$t/l-depver"
lock 0.159.2 1.0.0 "$(h 2)" 0 > "$t/l-depsum"
lock 0.159.2 1.0.0 "$(h 1)" 1 > "$t/l-added"
L="$here/cocalc-lock-diff.py"
expect ok   "lock: only a workspace version changes"   -- python3 -I "$L" "$t/l-old" "$t/l-good"
expect fail "lock: a registry crate's version changes" -- python3 -I "$L" "$t/l-old" "$t/l-depver"
expect fail "lock: a registry crate's checksum changes" -- python3 -I "$L" "$t/l-old" "$t/l-depsum"
expect fail "lock: a package is added"                 -- python3 -I "$L" "$t/l-old" "$t/l-added"

# ---------- cocalc-provenance.sh (local fixture upstream) ----------
g() { git -C "$1" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "${@:2}"; }
up="$t/upstream"; mkdir -p "$up/codex-rs/http-client/src" "$up/.github/scripts"
git init -q "$up"
lock 0.0.0 1.0.0 "$(h 1)" 0 > "$up/codex-rs/Cargo.lock"; echo a > "$up/codex-rs/http-client/src/client_builder.rs"; echo x > "$up/README"
g "$up" add -A; g "$up" commit -q -m upstream; g "$up" tag -a rust-v0.159.2 -m rust-v0.159.2
upc="$(git -C "$up" rev-parse HEAD)"
mkrepo() {  # $1 name, $2 mutation: good|badpath|lockdep
  local r="$t/$1"; git clone -q "$up" "$r"
  echo b > "$r/codex-rs/http-client/src/client_builder.rs"
  case "$2" in
    good) lock 0.159.2 1.0.0 "$(h 1)" 0 > "$r/codex-rs/Cargo.lock" ;;
    badpath) lock 0.159.2 1.0.0 "$(h 1)" 0 > "$r/codex-rs/Cargo.lock"; echo y > "$r/README" ;;
    lockdep) lock 0.159.2 1.0.1 "$(h 1)" 0 > "$r/codex-rs/Cargo.lock" ;;
    # a non-allowlisted top-level file renamed onto an allowlisted path OUTSIDE codex-rs (absent upstream), so only
    # the path allowlist can catch it, and only if renames are not collapsed into the new path
    rename) lock 0.159.2 1.0.0 "$(h 1)" 0 > "$r/codex-rs/Cargo.lock"; mkdir -p "$r/.github/scripts"
            git -C "$r" mv README .github/scripts/install-musl-build-tools.sh ;;
  esac
  g "$r" add -A; g "$r" commit -q -m cocalc
}
mkrepo good good; mkrepo badpath badpath; mkrepo lockdep lockdep; mkrepo rename rename
export COCALC_PROVENANCE_SELFTEST=1 SELFTEST_UPSTREAM_REPO="$up" SELFTEST_UPSTREAM_COMMIT="$upc"
export SELFTEST_RUST_TREE="$(git -C "$t/good" rev-parse HEAD:codex-rs)"
V="$here/cocalc-provenance.sh"
expect ok   "provenance: good fixture"                          -- bash "$V" "$t/good" "$(git -C "$t/good" rev-parse HEAD)"
expect fail "provenance: HEAD is not the expected commit"       -- bash "$V" "$t/good" "$upc"
expect fail "provenance: a change outside the allowlist"        -- bash "$V" "$t/badpath" "$(git -C "$t/badpath" rev-parse HEAD)"
expect fail "provenance: Cargo.lock changes a registry crate"   -- bash "$V" "$t/lockdep" "$(git -C "$t/lockdep" rev-parse HEAD)"
[ ! -e "$up/.github/scripts/install-musl-build-tools.sh" ] && [ "$(git -C "$t/rename" rev-parse HEAD:codex-rs)" = "$SELFTEST_RUST_TREE" ] \
  && { pass=$((pass + 1)); echo "ok   provenance: the rename fixture leaves codex-rs untouched and the target path is new"; } \
  || { fail=$((fail + 1)); echo "FAIL provenance: the rename fixture is not isolated to the allowlist check"; }
expect_msg "provenance: a non-allowlisted file renamed onto an allowlisted path" "outside the allowlist: README" \
  -- bash "$V" "$t/rename" "$(git -C "$t/rename" rev-parse HEAD)"
# negative control: the same case PASSES when --no-renames is removed (so the case tests exactly that option)
sed 's/ --no-renames//g' "$V" > "$t/provenance-renames.sh"; cp "$here/cocalc-lock-diff.py" "$t/"
grep -q -- '--no-renames' "$t/provenance-renames.sh" && { fail=$((fail + 1)); echo "FAIL control copy still has --no-renames"; }
expect ok   "provenance (control): without --no-renames the rename slips through" -- bash "$t/provenance-renames.sh" "$t/rename" "$(git -C "$t/rename" rev-parse HEAD)"
touch "$t/good/untracked-file"
expect fail "provenance: an untracked file in the tree"         -- bash "$V" "$t/good" "$(git -C "$t/good" rev-parse HEAD)"
rm -f "$t/good/untracked-file"
git clone -q --depth 1 "file://$t/good" "$t/shallow"
expect fail "provenance: a shallow clone"                       -- bash "$V" "$t/shallow" "$(git -C "$t/good" rev-parse HEAD)"
SELFTEST_UPSTREAM_COMMIT="$(h 5 | cut -c1-40)" expect fail "provenance: the tag resolves elsewhere" -- bash "$V" "$t/good" "$(git -C "$t/good" rev-parse HEAD)"
SELFTEST_RUST_TREE="$(h 6 | cut -c1-40)" expect fail "provenance: another codex-rs tree" -- bash "$V" "$t/good" "$(git -C "$t/good" rev-parse HEAD)"
unset COCALC_PROVENANCE_SELFTEST SELFTEST_UPSTREAM_REPO SELFTEST_UPSTREAM_COMMIT SELFTEST_RUST_TREE

# ---------- cocalc-notices.py ----------
s="$t/good"; mkdir -p "$s/codex-rs/vendor/bubblewrap"
echo "Apache License 2.0 text" > "$s/LICENSE"; echo "upstream NOTICE" > "$s/NOTICE"; echo "LGPL text" > "$s/codex-rs/vendor/bubblewrap/COPYING"
reg="$t/registry"; mkdir -p "$reg/serde-1.0.0" "$reg/nolic-1.0.0" "$reg/empty-1.0.0"
echo "MIT License Copyright (c) serde" > "$reg/serde-1.0.0/LICENSE-MIT"; echo "Apache text" > "$reg/serde-1.0.0/LICENSE-APACHE"
: > "$reg/empty-1.0.0/LICENSE"
meta() {  # $1 = the third-party crate dir name
  python3 -I - "$t" "$reg/$1" <<'PY'
import json, sys
t, dep = sys.argv[1], sys.argv[2]
roots = ["codex-cli", "codex-code-mode-host", "codex-bwrap"]
pk = [{"id": r, "name": r, "version": "0.159.2", "source": None, "license": "Apache-2.0", "manifest_path": f"{t}/good/codex-rs/{r}/Cargo.toml"} for r in roots]
pk.append({"id": "dep", "name": dep.split("/")[-1].rsplit("-", 1)[0], "version": "1.0.0", "source": "registry+https://github.com/rust-lang/crates.io-index",
           "license": "MIT OR Apache-2.0", "manifest_path": f"{dep}/Cargo.toml", "repository": "https://example.invalid/dep"})
nodes = [{"id": r, "deps": [{"pkg": "dep", "dep_kinds": [{"kind": None}]}] if r == "codex-cli" else []} for r in roots]
nodes.append({"id": "dep", "deps": []})
print(json.dumps({"packages": pk, "resolve": {"nodes": nodes}}))
PY
}
meta serde-1.0.0 > "$t/meta-good.json"; meta nolic-1.0.0 > "$t/meta-nolic.json"; meta empty-1.0.0 > "$t/meta-empty.json"
N="$here/cocalc-notices.py"; c="$(git -C "$s" rev-parse HEAD)"
nat="musl|1.2.5|MIT|$reg/serde-1.0.0/LICENSE-MIT"
expect ok   "notices: good fixture"                     -- python3 -I "$N" "$t/meta-good.json" x86_64-unknown-linux-musl "$s" "$t/n1" "$c" "$upc" --native "$nat"
grep -q "MIT License Copyright (c) serde" "$t/n1/THIRD-PARTY-NOTICES" && grep -q "^used: MIT$" "$t/n1/THIRD-PARTY-NOTICES" \
  && { pass=$((pass + 1)); echo "ok   notices: full license text and the elected license are in the output"; } \
  || { fail=$((fail + 1)); echo "FAIL notices: full license text or the election is missing"; }
expect fail "notices: a crate with no license file"     -- python3 -I "$N" "$t/meta-nolic.json" x86_64-unknown-linux-musl "$s" "$t/n2" "$c" "$upc"
expect fail "notices: an empty license file"            -- python3 -I "$N" "$t/meta-empty.json" x86_64-unknown-linux-musl "$s" "$t/n3" "$c" "$upc"
expect fail "notices: a native license file is missing" -- python3 -I "$N" "$t/meta-good.json" x86_64-unknown-linux-musl "$s" "$t/n4" "$c" "$upc" --native "musl|1.2.5|MIT|$t/nope"
[ ! -e "$t/n2" ] && [ ! -e "$t/n3" ] && [ ! -e "$t/n4" ] \
  && { pass=$((pass + 1)); echo "ok   notices: a failing run writes nothing"; } || { fail=$((fail + 1)); echo "FAIL notices: a failing run wrote output"; }

echo "selftest: pass=$pass fail=$fail"
[ "$fail" = 0 ]
