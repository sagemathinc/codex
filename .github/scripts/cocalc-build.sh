#!/usr/bin/env bash
# CoCalc Codex 0.159.2 build wrapper: one target, one provenance chain.
#   usage: cocalc-build.sh TARGET MODE SRC OUT EXPECTED_SOURCE_COMMIT
#   MODE original: run SRC's OWN .github/scripts/build-cocalc-linux.sh unchanged. This is how the published
#                  v0.159.2-cocalc-musl-1 bytes were made (x64 native from 6e7e45e3, arm64 cross from e74943b0),
#                  so a rebuild in this mode is the check of the pins cocalc-ai consumes today.
#   MODE repro:    the same script with build paths remapped to constants and SOURCE_DATE_EPOCH set to the
#                  source commit time, so two builders can produce byte-equal binaries. Not expected to equal
#                  the published pins (other flags); a repro-mode release needs its own pin update and review.
# Logs the toolchain, writes OUT/SHA256SUMS (binaries and .xz), the notice set and OUT/BUILD-INFO.
# Needs no secret; reads none.
set -euo pipefail
target="${1:?usage}"; mode="${2:?usage}"; src="${3:?usage}"; out="${4:?usage}"; expected_source="${5:?usage}"
here="$(cd "$(dirname "$0")" && pwd)"
upstream="ff6aec96948b70d94983af2641a6b67c94faeff5"
case "$mode" in original | repro) ;; *) echo "MODE must be original or repro" >&2; exit 1 ;; esac
src="$(cd "$src" && pwd)"
mkdir -p "$out"; out="$(cd "$out" && pwd)"

bash "$here/cocalc-provenance.sh" "$src" "$expected_source"

echo "== toolchain"
rustc -vV; cargo -vV
zig version
xz --version | head -n 1
uname -srm
. /etc/os-release && echo "os: $PRETTY_NAME"

if [ "$mode" = repro ]; then
  cargo_home="${CARGO_HOME:-$HOME/.cargo}"
  rustup_home="${RUSTUP_HOME:-$HOME/.rustup}"
  # codex-rs/.cargo/config.toml sets rustflags only for Windows targets, so RUSTFLAGS overrides nothing here
  export RUSTFLAGS="--remap-path-prefix=$src=/codex --remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$rustup_home=/rustup"
  SOURCE_DATE_EPOCH="$(git -C "$src" show -s --format=%ct HEAD)"
  export SOURCE_DATE_EPOCH
  echo "repro: RUSTFLAGS=$RUSTFLAGS SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH"
fi

echo "== build ($mode) $target from $expected_source"
echo "command: bash $src/.github/scripts/build-cocalc-linux.sh $target"
bash "$src/.github/scripts/build-cocalc-linux.sh" "$target"

case "$target" in x86_64-unknown-linux-musl) arch=x64 ;; aarch64-unknown-linux-musl) arch=arm64 ;; esac
mkdir -p "$out/files"
for binary in codex codex-code-mode-host bwrap; do
  f="$src/dist-cocalc/$binary-v0.159.2-linux-$arch"
  # portable: static, no interpreter, no shared libraries
  ! readelf -l "$f" | grep -q 'Requesting program interpreter' || { echo "$f has an ELF interpreter" >&2; exit 1; }
  ! readelf -d "$f" | grep -q '(NEEDED)' || { echo "$f needs shared libraries" >&2; exit 1; }
  cp "$f" "$f.xz" "$out/files/"
done
(cd "$out/files" && sha256sum -- * | LC_ALL=C sort -k2) > "$out/SHA256SUMS"
echo "== sha256 ($arch, $mode)"; cat "$out/SHA256SUMS"

(cd "$src/codex-rs" && cargo metadata --locked --format-version 1 --filter-platform "$target") > "$out/cargo-metadata.json"
python3 "$here/cocalc-notices.py" "$out/cargo-metadata.json" "$target" "$src" "$out/notices" "$expected_source" "$upstream"
rm -f "$out/cargo-metadata.json"
(cd "$out/notices" && sha256sum -- * | LC_ALL=C sort -k2) > "$out/NOTICES-SHA256SUMS"
cat "$out/NOTICES-SHA256SUMS"

{
  echo "target $target"; echo "arch $arch"; echo "mode $mode"; echo "source_commit $expected_source"
  echo "upstream_commit $upstream"; echo "rustc $(rustc -V)"; echo "zig $(zig version)"
  [ "$mode" = repro ] && echo "source_date_epoch $SOURCE_DATE_EPOCH"
} > "$out/BUILD-INFO"
cat "$out/BUILD-INFO"
