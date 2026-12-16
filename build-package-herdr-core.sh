#!/usr/bin/env bash

# herdr-core (`hc`), the terminal server the Herdr desktop app (herdr-app)
# runs its terminals in, built from source. Upstream's own install is a
# curl | sh into ~/.local/bin that updates itself with `hc update`; built
# into /usr/bin, `hc update` refuses ("isn't writable by you") and apt
# updates it instead.
#
# Prerequisites on the build machine, as for build-package-ttfx.sh -
# Debian's newer Rust (rustc-web, 1.96 in Debian 13; herdr-core needs
# 1.95), with the arm64 standard library and linker for cross-compiling:
#   sudo dpkg --add-architecture arm64 && sudo apt update
#   sudo apt install rustc-web cargo-web libstd-rust-web-dev:arm64 gcc-aarch64-linux-gnu
# Zig, for the vendored Ghostty, comes from common.sh's use_zig.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="0.1.23"
# Package revision, for a rebuild of the same herdr-core version; reset it
# to 1 for a new upstream VERSION.
REVISION="1"
# The commit tag v${VERSION} pointed at when it was reviewed; clone_pinned
# stops if the tag has moved since. A new VERSION needs its own:
#   git ls-remote https://github.com/herdrdev/herdr-core.git refs/tags/v<version>
COMMIT="d21484342a1431b018f41e753b328ad049983649"
NAME="herdr-core"
DESC="Terminals for programs and coding agents that stay alive (hc)"
REPO="herdrdev/${NAME}"
URL="https://github.com/${REPO}"

package_version "${NAME}" "${VERSION}-${REVISION}"

# The arm64 build is a cross-build from amd64, as Zig's is.
if [ "$(dpkg --print-architecture)" != "amd64" ]; then
  echo "This build runs on amd64 only" >&2
  exit 1
fi

rm -f "${STAGING_DIR}"/${NAME}_*.deb
enter_work_dir
use_zig

echo
echo "Cloning v${VERSION}"
clone_pinned "${URL}.git" "v${VERSION}" "${COMMIT}" src
cd src

declare -A RUST_TARGET=(
  [amd64]="x86_64-unknown-linux-gnu"
  [arm64]="aarch64-unknown-linux-gnu"
)

for ARCHITECTURE in amd64 arm64; do
  TARGET="${RUST_TARGET[${ARCHITECTURE}]}"

  echo
  echo "Building ${ARCHITECTURE} binary (${TARGET})"
  if [ "${ARCHITECTURE}" = "arm64" ]; then
    export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc
  fi
  cargo build --release --locked -p ${NAME} --target "${TARGET}"

  BIN="target/${TARGET}/release/${NAME}"
  # The app checks a core it finds by running it, and so does this.
  if [ "${ARCHITECTURE}" = "amd64" ] && [ "$("${BIN}" --version)" != "hc ${VERSION}" ]; then
    echo "${BIN} isn't hc ${VERSION}" >&2
    exit 1
  fi

  # Upstream's installer links hc to herdr-core; the app looks for either.
  rm -rf pkgroot
  install -D -m 755 "${BIN}" pkgroot/usr/bin/${NAME}
  ln -s ${NAME} pkgroot/usr/bin/hc
  install -D -m 644 LICENSE pkgroot/usr/share/doc/${NAME}/LICENSE
  install -D -m 644 README.md pkgroot/usr/share/doc/${NAME}/README.md
  install -D -m 644 vendor/ghostty/LICENSE pkgroot/usr/share/doc/${NAME}/LICENSE.ghostty

  echo
  echo "Building ${ARCHITECTURE} package"
  fpm -s dir -t deb -C pkgroot \
    --maintainer "Doug Burks <https://github.com/dougburks/ohmydebn>" \
    -n "${NAME}" \
    -v "${VERSION}" \
    --iteration "${REVISION}" \
    --package "${STAGING_DIR}/" \
    --architecture ${ARCHITECTURE} \
    --description "${DESC}" \
    --url "${URL}" \
    --license "Apache-2.0" \
    --depends libc6 \
    --depends libgcc-s1 \
    usr
done

cd - >/dev/null

echo
echo "Including both packages in testing repo"
include_testing ${NAME} \
  "${STAGING_DIR}/${NAME}_${VERSION}-${REVISION}_amd64.deb" \
  "${STAGING_DIR}/${NAME}_${VERSION}-${REVISION}_arm64.deb"

upload_testing
