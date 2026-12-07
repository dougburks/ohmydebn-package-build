#!/bin/bash

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

PACKAGE="ohmydebn-gtile"
SOURCE_DIR="${GIT_ROOT}/gTile-OhMyDebn"
VERSION=$(jq -r '.version' "${SOURCE_DIR}/metadata.json")
package_version "${PACKAGE}" "${VERSION}"
rm -f "${STAGING_DIR}"/${PACKAGE}_*.deb
stage_checkout "${SOURCE_DIR}" gtile

fpm -s dir \
  -t deb \
  -n ${PACKAGE} \
  -v ${VERSION} \
  --package "${STAGING_DIR}/" \
  -a all \
  --maintainer "Doug Burks <https://github.com/dougburks/ohmydebn>" \
  --description "gtile-OhMyDebn extension for Cinnamon desktop" \
  --url "https://ohmydebn.org" \
  -x usr/share/cinnamon/extensions/gTile@OhMyDebn/.git \
  "${STAGED_DIR}/"=/usr/share/cinnamon/extensions/gTile@OhMyDebn

echo
ls -alh "${STAGING_DIR}"/${PACKAGE}_*.deb
echo
include_testing ${PACKAGE} "${STAGING_DIR}/${PACKAGE}_${VERSION}_all.deb"

upload_testing
