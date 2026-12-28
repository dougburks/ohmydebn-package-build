#!/usr/bin/env bash

# Aether, the theme builder. It stays at 4.33.0: Aether 5 runs only on
# Omarchy 4.5 and later (it asks `omarchy version`, and shows nothing but an
# error for any other answer), and upstream names 4.33.0 as the version for
# Debian.
#
# It's built here from upstream's source, for two reasons:
# - Its toolbar offers every newer release, and clicking that replaced the
#   package's Aether with Aether 5, which doesn't start here at all (it
#   needs Omarchy, and WebKitGTK 6.0). Upstream has a build-time switch for
#   packaged copies, packageUpdateCommand, which turns off the check, the
#   button and `aether upgrade`.
# - Upstream's amd64 binary was compiled on Ubuntu 26.04, whose gcc targets
#   x86-64-v3, so it doesn't start on older CPUs (Intel before Haswell,
#   2013): "CPU ISA level is lower than required"
#   (https://github.com/omacom/aether/issues/147, fixed only in Aether 5).
#
# Prerequisites on the build machine: gcc, pkg-config and what
# build-package-ttfx.sh needs to cross-build for arm64 (the arm64
# architecture enabled in dpkg, and gcc-aarch64-linux-gnu). Nothing else is
# installed: Go, Node.js and the libraries' headers are unpacked into
# WORK_DIR.

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

VERSION="4.33.0"
# Package revision, for a rebuild of the same Aether version. Reset it to 1
# for a new upstream VERSION.
REVISION="2"
# The commit tag v${VERSION} pointed at when it was reviewed; clone_pinned
# stops if the tag has moved since.
COMMIT="a7a7c3799da25a1102a1ab6105a67e5db95d495f"
# The Go upstream's own 4.33.0 binary was built with, checked against the
# digest go.dev publishes (https://go.dev/dl/?mode=json&include=all). Debian
# 13's is too old.
GO_VERSION="1.25.14"
GO_SHA256="a21ae5633a269bcd7e90cf767e48225633795e99d831742cbf3397064fee7712"
# Node.js builds the interface, and isn't shipped. The frontend needs 22.22.2
# or later, which Debian 13 doesn't have. Its digest is in SHASUMS256.txt at
# https://nodejs.org/dist/v<version>/.
NODE_VERSION="22.24.0"
NODE_SHA256="d97f6cf3dcda8aac8401ffc168b0e6b6debb387a10816752e40e4bc88de33fa2"
# The newest glibc the binary may need: Ubuntu 24.04's, the oldest on a
# distro OhMyDebn supports.
MAX_GLIBC="2.39"
NAME="aether"
AUTHOR="omacom"
DESC="Desktop theming application"
PACKAGE_NAME="ohmydebn-${NAME}"
REPO="${AUTHOR}/${NAME}"
URL="https://github.com/${REPO}"

package_version "${PACKAGE_NAME}" "${VERSION}-${REVISION}"

if [ "$(dpkg --print-architecture)" != "amd64" ]; then
  echo "This build runs on amd64 only" >&2
  exit 1
fi
for ARCHITECTURE in amd64 arm64; do
  if [[ " $(dpkg --print-architecture) $(dpkg --print-foreign-architectures | xargs) " != *" ${ARCHITECTURE} "* ]]; then
    echo "dpkg doesn't have ${ARCHITECTURE} enabled. Run:" >&2
    echo "  sudo dpkg --add-architecture ${ARCHITECTURE} && sudo apt update" >&2
    exit 1
  fi
done

rm -f "${STAGING_DIR}"/${PACKAGE_NAME}*.deb
enter_work_dir

# Download a toolchain's tarball, check it and unpack it into <dir>.
# Usage: fetch_toolchain <url> <sha256> <dir>
fetch_toolchain() {
  local file
  file="$(basename "$1")"
  wget -q "$1"
  echo "$2  ${file}" | sha256sum -c -
  mkdir "$3"
  tar -xf "${file}" -C "$3" --strip-components=1
  rm -f "${file}"
}

# Unpack GTK's and WebKit's headers and libraries for <arch>, with everything
# they need, into WORK_DIR/sysroot-<arch>. The two architectures' -dev
# packages can't be installed side by side (libpsl-dev's differ in a shared
# file, and apt removes the other WebKit's). apt picks and downloads them as
# for an empty system, and checks them against its signed package lists as
# always; it needs no root, since nothing is installed.
# Usage: make_sysroot <arch>
make_sysroot() {
  local arch="$1" debs="${WORK_DIR}/debs-$1" root="${WORK_DIR}/sysroot-$1" deb
  mkdir -p "${debs}/partial" "${root}/usr/lib" "${root}/usr/bin" "${root}/usr/sbin"
  : >"${debs}/status"
  apt-get -qq -y --download-only --no-install-recommends \
    -o Dir::State::status="${debs}/status" \
    -o Dir::Cache::archives="${debs}" \
    -o Dir::Cache::pkgcache="" -o Dir::Cache::srcpkgcache="" \
    -o Debug::NoLocking=1 \
    -o APT::Architecture="${arch}" -o APT::Architectures="${arch}" \
    install libc6-dev libgtk-3-dev libwebkit2gtk-4.1-dev >/dev/null
  # A merged /usr, as on an installed system: libc's linker script names
  # its files under /lib.
  ln -s usr/lib "${root}/lib"
  ln -s usr/bin "${root}/bin"
  ln -s usr/sbin "${root}/sbin"
  for deb in "${debs}"/*.deb; do
    dpkg-deb --fsys-tarfile "${deb}" | tar -x --keep-directory-symlink --no-same-owner -C "${root}"
  done
  rm -rf "${debs}"
}

# The steps `wails build` runs, without its command-line tool: the
# interface, then Go with Wails's build tags. Everything the build downloads
# goes in WORK_DIR, and the lockfiles pin it: npm ci checks each package
# against package-lock.json, and Go each module against go.sum.
export npm_config_cache="${WORK_DIR}/npm-cache" npm_config_update_notifier=false
export GOPATH="${WORK_DIR}/gopath" GOCACHE="${WORK_DIR}/gocache"
export GOTOOLCHAIN=local GOTELEMETRY=off
# Go makes its module cache read-only, which the cleanup of WORK_DIR
# couldn't delete.
export GOFLAGS="-modcacherw -mod=readonly"

echo
echo "Downloading Go ${GO_VERSION} and Node.js ${NODE_VERSION}"
fetch_toolchain "https://go.dev/dl/go${GO_VERSION}.linux-amd64.tar.gz" "${GO_SHA256}" "${WORK_DIR}/go"
fetch_toolchain "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-linux-x64.tar.xz" "${NODE_SHA256}" "${WORK_DIR}/node"
export PATH="${WORK_DIR}/go/bin:${WORK_DIR}/node/bin:${PATH}"

echo
echo "Cloning v${VERSION}"
clone_pinned "${URL}.git" "v${VERSION}" "${COMMIT}" src

echo
echo "Building the interface"
(
  cd src/frontend
  # The version the About page shows, which upstream's release sets too.
  npm version "${VERSION}" --no-git-tag-version --allow-same-version >/dev/null
  # No package needs its install script on Linux, so none may run one.
  npm ci --ignore-scripts --no-audit --no-fund
  npm run build
)

# Build aether-linux-<arch> in WORK_DIR.
# Usage: build_binary <arch>
build_binary() {
  local arch="$1" binary="${WORK_DIR}/${NAME}-linux-$1" root="${WORK_DIR}/sysroot-$1"
  local triplet cflags isa glibc
  # The hardening upstream's build got from Ubuntu's gcc, which has it on by
  # default (Debian's doesn't).
  cflags="-O2 -fstack-protector-strong -D_FORTIFY_SOURCE=3"
  case "${arch}" in
  # Any 64-bit CPU, whatever this machine's gcc targets by default.
  amd64) triplet=x86_64-linux-gnu cflags+=" -march=x86-64" ;;
  arm64) triplet=aarch64-linux-gnu ;;
  esac

  make_sysroot "${arch}"
  (
    cd "${WORK_DIR}/src"
    export PKG_CONFIG_SYSROOT_DIR="${root}"
    export PKG_CONFIG_LIBDIR="${root}/usr/lib/${triplet}/pkgconfig:${root}/usr/share/pkgconfig"
    CGO_ENABLED=1 GOOS=linux GOARCH="${arch}" GOAMD64=v1 \
      CC="${triplet}-gcc --sysroot=${root}" CGO_CFLAGS="${cflags}" \
      go build -trimpath -buildvcs=false -tags desktop,production,webkit2_41 \
      -ldflags "-w -s -X aether/cli.Version=${VERSION} -X aether/internal/update.packageUpdateCommand=ohmydebn-update" \
      -o "${binary}" .
  )
  rm -rf "${root}"

  if [ "${arch}" = "amd64" ]; then
    if [[ "$("${binary}" --version)" != *"${VERSION}"* ]]; then
      echo "The build isn't Aether ${VERSION}" >&2
      exit 1
    fi
    # It must refuse to upgrade itself, naming OhMyDebn's updater instead.
    # Without the switch it would go ahead, so not where it could: no
    # network, in a namespace of its own.
    if [[ "$(unshare -rn "${binary}" upgrade 2>&1 </dev/null || true)" != *ohmydebn-update* ]]; then
      echo "The build would upgrade itself" >&2
      exit 1
    fi
    isa=$(LC_ALL=C readelf -n "${binary}" | grep "x86 ISA needed" || true)
    if [[ "${isa}" == *x86-64-v[2-4]* ]]; then
      echo "The build wouldn't start on older CPUs: ${isa}" >&2
      exit 1
    fi
  fi
  glibc=$(LC_ALL=C readelf -V "${binary}" | grep -o 'GLIBC_[0-9.]*' | sort -Vu | tail -1)
  glibc="${glibc#GLIBC_}"
  if [[ -z "${glibc}" ]] || dpkg --compare-versions "${glibc}" gt "${MAX_GLIBC}"; then
    echo "The build needs glibc ${glibc:-(unknown)}; Ubuntu 24.04 has ${MAX_GLIBC}" >&2
    exit 1
  fi
  echo "Built; needs glibc ${glibc} or later"
}

# The URL handler comes from this checkout, which keeps the checkout's own
# mode (group-writable under a desktop's umask), so it's packaged from a
# copy with the mode it should have.
install -m 0644 "${BUILD_DIR}/li.oever.aether.url-handler.desktop" li.oever.aether.url-handler.desktop

for ARCHITECTURE in amd64 arm64; do
  echo
  echo "Building ${ARCHITECTURE} binary"
  build_binary "${ARCHITECTURE}"
  chmod +x ${NAME}-linux-${ARCHITECTURE}

  echo
  echo "Building ${ARCHITECTURE} package"
  fpm -s dir -t deb \
    --maintainer "Doug Burks <https://github.com/dougburks/ohmydebn>" \
    -n "${PACKAGE_NAME}" \
    -v "${VERSION}" \
    --iteration "${REVISION}" \
    --package "${STAGING_DIR}/" \
    --architecture ${ARCHITECTURE} \
    --description "${DESC}" \
    --url "${URL}" \
    --license "MIT" \
    -d libwebkit2gtk-4.1-0 \
    -d libgtk-3-0 \
    -d libgtk-layer-shell0 \
    -d gstreamer1.0-plugins-good \
    -d ffmpeg \
    li.oever.aether.url-handler.desktop=/usr/share/applications/li.oever.aether.url-handler.desktop \
    ${NAME}-linux-${ARCHITECTURE}=/usr/share/aether/${NAME}

  echo
  echo "Removing ${ARCHITECTURE} binary"
  rm -f ${NAME}-linux-${ARCHITECTURE}
done

echo
echo "Including both packages in testing repo"
include_testing ${PACKAGE_NAME} \
  "${STAGING_DIR}/${PACKAGE_NAME}_${VERSION}-${REVISION}_amd64.deb" \
  "${STAGING_DIR}/${PACKAGE_NAME}_${VERSION}-${REVISION}_arm64.deb"

upload_testing
