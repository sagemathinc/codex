#!/usr/bin/env bash
# CoCalc build provenance for the patched Codex 0.159.2 release (read-only; fails closed).
#   usage: cocalc-provenance.sh SRC EXPECTED_SOURCE_COMMIT
# SRC is a checkout of sagemathinc/codex at the build commit, with complete commit history. Checks and logs:
#   - SRC HEAD equals EXPECTED_SOURCE_COMMIT (full sha), and the tree is fully clean: no modified, untracked or
#     ignored file (anything present before the build could influence it);
#   - the history is complete (not shallow), so ancestry and diffs are computed, not assumed;
#   - upstream tag rust-v0.159.2, fetched from openai/codex, resolves to EXPECTED_UPSTREAM_COMMIT; whether the tag
#     is annotated and signed is logged (a signature is logged, not trusted, here);
#   - the upstream commit is an ancestor of HEAD, and the CoCalc commits on top only touch the allowlisted paths;
#   - codex-rs/Cargo.lock: sha256 at the tag and at HEAD; every changed line is a "version" line of a [[package]]
#     block that has no "source" line (a workspace crate), so no third-party dependency changes;
#   - the codex-rs tree sha (equal for x64 6e7e45e3 and arm64 e74943b0).
set -euo pipefail
src="${1:?usage: cocalc-provenance.sh SRC EXPECTED_SOURCE_COMMIT}"
expected_source="${2:?usage: cocalc-provenance.sh SRC EXPECTED_SOURCE_COMMIT}"
here="$(cd "$(dirname "$0")" && pwd)"
upstream_repo="https://github.com/openai/codex.git"
upstream_tag="rust-v0.159.2"
expected_upstream="ff6aec96948b70d94983af2641a6b67c94faeff5"
expected_rust_tree="f230f129581ade7f9d56ebd2e470c694a0fbee8d"
# the only paths the CoCalc commits may change (the TCP user timeout patch, the lock version bump, the build recipe)
allowed_paths=(
  .github/scripts/build-cocalc-linux.sh
  .github/scripts/install-musl-build-tools.sh
  codex-rs/Cargo.lock
  codex-rs/http-client/src/client_builder.rs
  codex-rs/login/src/auth/default_client.rs
)
fail() { echo "PROVENANCE FAIL: $*" >&2; exit 1; }
# cocalc-selftest.sh only: a local upstream and its expected values; cocalc-build.sh refuses to run with this set
if [ "${COCALC_PROVENANCE_SELFTEST:-}" = 1 ]; then
  upstream_repo="${SELFTEST_UPSTREAM_REPO:?}"; expected_upstream="${SELFTEST_UPSTREAM_COMMIT:?}"
  expected_rust_tree="${SELFTEST_RUST_TREE:?}"
  echo "PROVENANCE SELFTEST MODE (local fixture upstream)"
fi
[[ "$expected_source" =~ ^[0-9a-f]{40}$ ]] || fail "EXPECTED_SOURCE_COMMIT must be a full 40-hex sha"

head="$(git -C "$src" rev-parse HEAD)"
echo "source commit: $head"
[ "$head" = "$expected_source" ] || fail "HEAD $head is not the expected $expected_source"
dirty="$(git -C "$src" status --porcelain --untracked-files=all --ignored)"
[ -z "$dirty" ] || fail "the tree is not clean (modified, untracked or ignored files): $(head -n 3 <<<"$dirty")"
[ "$(git -C "$src" rev-parse --is-shallow-repository)" = false ] || fail "the clone is shallow; complete history is required"
echo "history: complete, $(git -C "$src" rev-list --count HEAD) commits"

git -C "$src" fetch --quiet --no-tags "$upstream_repo" "refs/tags/$upstream_tag:refs/tags/cocalc-upstream/$upstream_tag"
ref="refs/tags/cocalc-upstream/$upstream_tag"
resolved="$(git -C "$src" rev-parse "$ref^{commit}")"
echo "upstream tag: $upstream_repo $upstream_tag -> $resolved"
[ "$resolved" = "$expected_upstream" ] || fail "upstream tag resolves to $resolved, expected $expected_upstream"
if [ "$(git -C "$src" cat-file -t "$ref")" = tag ]; then
  if git -C "$src" cat-file -p "$ref" | grep -q -- '-----BEGIN'; then
    echo "upstream tag: annotated, carries a signature (not verified here: no pinned OpenAI key)"
  else
    echo "upstream tag: annotated, unsigned"
  fi
else
  echo "upstream tag: lightweight (no tag object, no signature)"
fi
git -C "$src" update-ref -d "$ref"

git -C "$src" merge-base --is-ancestor "$expected_upstream" "$head" || fail "upstream $expected_upstream is not an ancestor of $head"
echo "CoCalc commits on top of upstream:"
git -C "$src" log --format='  %H %s' "$expected_upstream..$head"
echo "CoCalc diff: sha256 $(git -C "$src" diff --no-renames "$expected_upstream" "$head" | sha256sum | cut -d' ' -f1)"
while IFS= read -r path; do
  ok=0
  for allowed in "${allowed_paths[@]}"; do [ "$path" = "$allowed" ] && ok=1; done
  [ "$ok" = 1 ] || fail "the CoCalc commits change a path outside the allowlist: $path"
  echo "  changed: $path"
done < <(git -C "$src" diff --no-renames --name-only "$expected_upstream" "$head")   # a rename lists both paths

lock=codex-rs/Cargo.lock
echo "Cargo.lock sha256 at upstream: $(git -C "$src" show "$expected_upstream:$lock" | sha256sum | cut -d' ' -f1)"
echo "Cargo.lock sha256 at source:   $(git -C "$src" show "$head:$lock" | sha256sum | cut -d' ' -f1)"
python3 -I "$here/cocalc-lock-diff.py" <(git -C "$src" show "$expected_upstream:$lock") <(git -C "$src" show "$head:$lock") \
  || fail "Cargo.lock changes more than workspace crate versions"

tree="$(git -C "$src" rev-parse "$head:codex-rs")"
echo "codex-rs tree: $tree"
[ "$tree" = "$expected_rust_tree" ] || fail "codex-rs tree $tree is not the released $expected_rust_tree"
echo "PROVENANCE OK"
