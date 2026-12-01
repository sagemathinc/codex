#!/usr/bin/env bash
# CoCalc Codex 0.159.2 build wrapper: one target, one provenance chain.
#   usage: cocalc-build.sh TARGET MODE SRC OUT EXPECTED_SOURCE_COMMIT
#   MODE original: run SRC's OWN .github/scripts/build-cocalc-linux.sh unchanged, in the paths the published
#                  v0.159.2-cocalc-musl-1 bytes were built in. The release binaries embed them (read from the
#                  shipped x64 binaries): source /home/user/codex-src-0.159.2, CARGO_HOME /home/user/.cargo,
#                  RUSTUP_HOME /home/user/.rustup (toolchain 1.95.0-x86_64-unknown-linux-gnu, rustc 59807616) and
#                  the musl tools under RUNNER_TEMP=/tmp/cocalc-codex-0159 (OpenSSL's ENGINESDIR/MODULESDIR). This
#                  mode refuses unless SRC, CARGO_HOME, RUSTUP_HOME and RUNNER_TEMP are exactly those.
#   MODE repro:    the same script with build paths remapped to constants and SOURCE_DATE_EPOCH set to the
#                  source commit time, so two builders can produce byte-equal binaries. Not expected to equal
#                  the published pins; a repro-mode release needs its own pin update and review.
# Logs the environment (OS, runner image, every installed package with its version), the toolchain, every
# secondary build input with its sha256, and writes OUT/SHA256SUMS (binaries and .xz), OUT/BUILD-INFO and
# OUT/packages-{before,after}.txt. Needs no secret; reads none.
set -euo pipefail
target="${1:?usage}"; mode="${2:?usage}"; src="${3:?usage}"; out="${4:?usage}"; expected_source="${5:?usage}"
here="$(cd "$(dirname "$0")" && pwd)"
case "$mode" in original | repro) ;; *) echo "MODE must be original or repro" >&2; exit 1 ;; esac
[ -z "${COCALC_PROVENANCE_SELFTEST:-}" ] || { echo "COCALC_PROVENANCE_SELFTEST is for cocalc-selftest.sh only" >&2; exit 1; }
case "$target" in
  x86_64-unknown-linux-musl) arch=x64 ;;
  aarch64-unknown-linux-musl) arch=arm64 ;;
  *) echo "unsupported target $target" >&2; exit 1 ;;
esac
src="$(cd "$src" && pwd -P)"
mkdir -p "$out"; out="$(cd "$out" && pwd -P)"
cargo_home="${CARGO_HOME:-$HOME/.cargo}"
rustup_home="${RUSTUP_HOME:-$HOME/.rustup}"

if [ "$mode" = original ]; then
  [ "$src" = /home/user/codex-src-0.159.2 ] || { echo "original mode: SRC must be /home/user/codex-src-0.159.2 (is $src)" >&2; exit 1; }
  [ "$cargo_home" = /home/user/.cargo ] || { echo "original mode: CARGO_HOME must be /home/user/.cargo (is $cargo_home)" >&2; exit 1; }
  [ "$rustup_home" = /home/user/.rustup ] || { echo "original mode: RUSTUP_HOME must be /home/user/.rustup (is $rustup_home)" >&2; exit 1; }
  [ "${RUNNER_TEMP:-}" = /tmp/cocalc-codex-0159 ] || { echo "original mode: RUNNER_TEMP must be /tmp/cocalc-codex-0159 (is ${RUNNER_TEMP:-unset})" >&2; exit 1; }
  [ ! -e /tmp/cocalc-codex-0159 ] || { echo "original mode: /tmp/cocalc-codex-0159 must not exist before the build" >&2; exit 1; }
fi

bash "$here/cocalc-provenance.sh" "$src" "$expected_source"

echo "== environment"
uname -srm
. /etc/os-release && echo "os: $PRETTY_NAME ($VERSION_ID)"
echo "runner image: ${ImageOS:-not a GitHub runner} ${ImageVersion:-}"
dpkg-query -W -f='${Package} ${Version} ${Architecture}\n' | LC_ALL=C sort > "$out/packages-before.txt"
echo "packages before: $(wc -l < "$out/packages-before.txt"), sha256 $(sha256sum "$out/packages-before.txt" | cut -d' ' -f1)"
echo "== toolchain"
rustc -vV; cargo -vV
echo "rustup toolchain: $(rustup show active-toolchain 2>/dev/null || echo unknown)"
echo "CARGO_HOME $cargo_home RUSTUP_HOME $rustup_home"
echo "zig $(zig version) at $(command -v zig)"
xz --version | head -n 1

if [ "$mode" = repro ]; then
  # codex-rs/.cargo/config.toml sets rustflags only for Windows targets, so RUSTFLAGS overrides nothing here
  export RUSTFLAGS="--remap-path-prefix=$src=/codex --remap-path-prefix=$cargo_home=/cargo --remap-path-prefix=$rustup_home=/rustup"
  SOURCE_DATE_EPOCH="$(git -C "$src" show -s --format=%ct HEAD)"
  export SOURCE_DATE_EPOCH
  echo "repro: RUSTFLAGS=$RUSTFLAGS SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH"
fi

echo "== rusty_v8 inputs, verified BEFORE the build"
# upstream's resolver downloads the per-target checksum manifest, checks it against the in-tree trusted sha256
# (third_party/v8/rusty_v8_<version>_release_manifests.sha256), then the archive and binding against it; the
# build reuses the same cached files. Here the three files must also equal the digests the caller pinned.
for v in COCALC_V8_MANIFEST_SHA256 COCALC_V8_ARCHIVE_SHA256 COCALC_V8_BINDING_SHA256; do
  [[ "${!v:-}" =~ ^[0-9a-f]{64}$ ]] || { echo "$v must be the pinned 64-hex digest" >&2; exit 1; }
done
v8="$(cd "$src" && CODEX_REPO_ROOT="$src" python3 - "$target" <<'PY'
import sys
from scripts.codex_package.targets import TARGET_SPECS
from scripts.codex_package.v8 import resolve_codex_v8_cargo_env
env = resolve_codex_v8_cargo_env(TARGET_SPECS[sys.argv[1]])
print(env["RUSTY_V8_ARCHIVE"]); print(env["RUSTY_V8_SRC_BINDING_PATH"])
PY
)"
v8_archive="$(sed -n 1p <<<"$v8")"; v8_binding="$(sed -n 2p <<<"$v8")"
v8_manifest="$(dirname "$v8_archive")/rusty_v8_ptrcomp_sandbox_release_${target}.sha256"
python3 -I "$here/cocalc-verify-digests.py" rusty_v8 \
  "$v8_manifest" "$COCALC_V8_MANIFEST_SHA256" "$v8_archive" "$COCALC_V8_ARCHIVE_SHA256" "$v8_binding" "$COCALC_V8_BINDING_SHA256"
grep -qx "$COCALC_V8_MANIFEST_SHA256  rusty_v8_ptrcomp_sandbox_release_${target}.sha256" "$src/third_party/v8/rusty_v8_150_4_0_release_manifests.sha256" \
  || { echo "the pinned rusty_v8 manifest digest is not the source tree's trusted one" >&2; exit 1; }

echo "== build ($mode) $target from $expected_source"
echo "command (cwd $src): bash .github/scripts/build-cocalc-linux.sh $target"
(cd "$src" && bash .github/scripts/build-cocalc-linux.sh "$target")

dpkg-query -W -f='${Package} ${Version} ${Architecture}\n' | LC_ALL=C sort > "$out/packages-after.txt"
echo "packages after: $(wc -l < "$out/packages-after.txt"), sha256 $(sha256sum "$out/packages-after.txt" | cut -d' ' -f1)"
echo "packages the recipe installed or changed:"
LC_ALL=C comm -13 "$out/packages-before.txt" "$out/packages-after.txt" | sed 's/^/  /'

echo "== secondary inputs"
tools="${RUNNER_TEMP:-/tmp/cocalc-codex-0159}"
find "$tools" -maxdepth 4 -type f \( -name '*.tar.gz' -o -name '*.tar.xz' -o -name '*.tgz' \) -printf '%p\n' 2>/dev/null \
  | LC_ALL=C sort | while IFS= read -r f; do echo "  $(sha256sum "$f" | cut -d' ' -f1)  $f"; done
# the build must not have replaced the rusty_v8 files verified above
python3 -I "$here/cocalc-verify-digests.py" rusty_v8-after \
  "$v8_manifest" "$COCALC_V8_MANIFEST_SHA256" "$v8_archive" "$COCALC_V8_ARCHIVE_SHA256" "$v8_binding" "$COCALC_V8_BINDING_SHA256"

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

{
  echo "target $target"; echo "arch $arch"; echo "mode $mode"; echo "source_commit $expected_source"
  echo "upstream_commit ff6aec96948b70d94983af2641a6b67c94faeff5"; echo "rustc $(rustc -V)"; echo "zig $(zig version)"
  echo "os $(. /etc/os-release && echo "$PRETTY_NAME")"; echo "runner_image ${ImageOS:-none} ${ImageVersion:-}"
  if [ "$mode" = repro ]; then echo "source_date_epoch $SOURCE_DATE_EPOCH"; fi
} > "$out/BUILD-INFO"
cat "$out/BUILD-INFO"
