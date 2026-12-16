#!/usr/bin/env bash

# Herdr, the desktop app for terminals and coding agents, built from
# source. Its terminals run in herdr-core (build-package-herdr-core.sh),
# which this package depends on. Upstream's own install is a curl | sh
# into ~/.local that updates itself; this build leaves out
# HERDR_APP_RELEASE, the build-time switch that turns on the app's
# updater, its usage telemetry and its feedback endpoint (src/update.rs,
# src/telemetry.rs, src/feedback.rs), so apt updates it and it sends
# nothing. The app installs a core itself (another curl | sh) only when it
# finds none, and with herdr-core installed it always finds /usr/bin/hc.
#
# Prerequisites on the build machine, beyond build-package-herdr-core.sh's
# (Debian's newer Rust plus the arm64 cross-build tools) - the headers the
# app's GPU, window and font libraries build against, for both
# architectures, and clang for the bindings generated from them:
#   sudo apt install pkg-config clang libclang-dev \
#     libxcb1-dev libxkbcommon-dev libxkbcommon-x11-dev libwayland-dev \
#     libvulkan-dev libfontconfig-dev libfreetype-dev
#   sudo apt install libxcb1-dev:arm64 libxkbcommon-dev:arm64 \
#     libxkbcommon-x11-dev:arm64 libwayland-dev:arm64 libvulkan-dev:arm64 \
#     libfontconfig-dev:arm64 libfreetype-dev:arm64
# Zig, for the vendored Ghostty, comes from common.sh's use_zig.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="0.1.21"
# Package revision, for a rebuild of the same Herdr version; reset it to 1
# for a new upstream VERSION.
REVISION="1"
# The commit tag v${VERSION} pointed at when it was reviewed; clone_pinned
# stops if the tag has moved since. A new VERSION needs its own:
#   git ls-remote https://github.com/herdrdev/herdr-app.git refs/tags/v<version>
COMMIT="4e6c8b3b3a146925aeae9069d4c06d328c2c44a1"
NAME="herdr-app"
DESC="Desktop app for terminals and coding agents that keep running"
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

# The oldest core this app works with, as upstream records it.
MIN_CORE=$(cat distribution/core-version)

declare -A RUST_TARGET=(
  [amd64]="x86_64-unknown-linux-gnu"
  [arm64]="aarch64-unknown-linux-gnu"
)
declare -A MULTIARCH=(
  [amd64]="x86_64-linux-gnu"
  [arm64]="aarch64-linux-gnu"
)

for ARCHITECTURE in amd64 arm64; do
  TARGET="${RUST_TARGET[${ARCHITECTURE}]}"

  echo
  echo "Building ${ARCHITECTURE} binary (${TARGET})"
  if [ "${ARCHITECTURE}" = "arm64" ]; then
    export CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc
    # The arm64 libraries' pkg-config files, not the build machine's.
    export PKG_CONFIG_ALLOW_CROSS=1
    export PKG_CONFIG_LIBDIR="/usr/lib/${MULTIARCH[arm64]}/pkgconfig:/usr/share/pkgconfig"
  fi
  env -u HERDR_APP_RELEASE cargo build --release --locked --target "${TARGET}"

  BIN="target/${TARGET}/release/${NAME}"
  if [ "${ARCHITECTURE}" = "amd64" ] && [ "$("${BIN}" --version)" != "${NAME} ${VERSION}" ]; then
    echo "${BIN} isn't ${NAME} ${VERSION}" >&2
    exit 1
  fi

  # What upstream's Linux install puts in place, system-wide: the binary,
  # its icon and its launcher entry (StartupWMClass is the window's class).
  rm -rf pkgroot
  install -D -m 755 "${BIN}" pkgroot/usr/bin/${NAME}
  install -D -m 644 assets/icons/herdr-ui-icon-clean.svg \
    pkgroot/usr/share/icons/hicolor/scalable/apps/${NAME}.svg
  install -d -m 755 pkgroot/usr/share/applications
  cat >pkgroot/usr/share/applications/${NAME}.desktop <<EOF
[Desktop Entry]
Type=Application
Name=Herdr
Comment=Terminals and coding agents that keep running
Exec=/usr/bin/${NAME}
Icon=${NAME}
Terminal=false
Categories=Development;
StartupWMClass=${NAME}
EOF
  chmod 644 pkgroot/usr/share/applications/${NAME}.desktop
  install -D -m 644 LICENSE pkgroot/usr/share/doc/${NAME}/LICENSE
  install -D -m 644 THIRD-PARTY-NOTICES pkgroot/usr/share/doc/${NAME}/THIRD-PARTY-NOTICES
  # The license texts THIRD-PARTY-NOTICES refers to.
  install -d -m 755 pkgroot/usr/share/doc/${NAME}/licenses
  install -m 644 licenses/* pkgroot/usr/share/doc/${NAME}/licenses/
  install -D -m 644 README.md pkgroot/usr/share/doc/${NAME}/README.md

  # fpm doesn't work out library dependencies. These are what the binary
  # links (libxcb, libxkbcommon, fontconfig, freetype) and what it opens
  # at run time: Vulkan to draw (mesa-vulkan-drivers has a driver for most
  # GPUs, and lavapipe for none, as in a VM), and xkbcommon-x11 for the
  # keyboard. Named here rather than left to Recommends, which MX Linux
  # turns off.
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
    --depends "herdr-core (>= ${MIN_CORE})" \
    --depends libc6 \
    --depends libgcc-s1 \
    --depends libxcb1 \
    --depends libxkbcommon0 \
    --depends libxkbcommon-x11-0 \
    --depends libfontconfig1 \
    --depends libfreetype6 \
    --depends libvulkan1 \
    --depends mesa-vulkan-drivers \
    usr
done

cd - >/dev/null

echo
echo "Including both packages in testing repo"
include_testing ${NAME} \
  "${STAGING_DIR}/${NAME}_${VERSION}-${REVISION}_amd64.deb" \
  "${STAGING_DIR}/${NAME}_${VERSION}-${REVISION}_arm64.deb"

upload_testing
