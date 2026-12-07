#!/bin/bash

set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/common.sh"

# Theme intros: the short silent clips Omarchy 4.5 added to its themes, one
# per background that has one. ohmydebn-theme-intro plays one full screen
# when a theme is switched to and at login, fading into the still background
# it ends on (a background without a clip gets the light intro, drawn live
# from the image, so without this package the themes still have intros).
# Packaged separately from ohmydebn-themes-omarchy because it's the one part
# worth leaving out (install/packaging/theme-intros.sh skips it on a
# Raspberry Pi, where intros don't play). Each clip is named after its
# background, so this package needs the ohmydebn-themes-omarchy built from
# the same releases.
#
# Since Omarchy 4.6 the clips are in omacom/omarchy-themes-intros
# (<theme>/<background name>.mp4), released on its own with date tags. They
# come from one tag of it, pinned by its commit (git checks every object
# against its hash), and are re-encoded to VP9 at no more than 1440 lines:
# about a quarter of the original download, and played by GStreamer's
# standard plugins rather than the separate H.264 decoder. They're installed
# where Omarchy installs them, <theme>/backgrounds/intros/.
INTROS_TAG="v2026.12.03"
INTROS_COMMIT="8d4535f6016bfe607b217e73462c0c79ab6080fe"
# The Omarchy release the themes package is built from (OMARCHY_THEMES_TAG,
# common.sh), with ~ so 4.5.0~rc3 sorts below a later 4.5.0: the same
# version as that package, which this one requires.
VERSION="${OMARCHY_THEMES_TAG#v}"
VERSION="${VERSION/-/\~}"
# Bumped whenever what's shipped under the same Omarchy release changes (a
# new INTROS_TAG, the encoding, the list below), so apt upgrades existing
# installs. Back to 1 for each new Omarchy release. Under 4.5.0~rc1: 2, the
# login entry moved to the ohmydebn package, now that every background has
# an intro. Under 4.6.0: the clips from omarchy-themes-intros v2026.12.03.
REVISION="1"
PACKAGE="ohmydebn-themes-omarchy-intros"
# A clip is shipped only for a theme the themes package ships (one in the
# omarchy checkout, at the release that package is built from) and a
# background it ships (in omarchy-themes-backgrounds at its pinned tag, and
# not one the themes package leaves out).
OMARCHY_THEMES_DIR="${GIT_ROOT}/omarchy/themes"
require_omarchy_checkout "${GIT_ROOT}/omarchy"
# Intros showing the OMARCHY wordmark, which would confuse OhMyDebn users.
# Every clip was checked frame by frame on 2026-10-20 (rc3 changed none,
# only dropping Osaka Jade's, and 4.5.0 none at all), and the clips
# omarchy-themes-intros v2026.12.03 added or changed on 2026-12-07; only this
# one does, and its background isn't shipped either (EXCLUDED_BACKGROUNDS in
# common.sh). A new or changed clip needs the same check.
EXCLUDED_INTROS=(
  "lumon/02-opinions-equally.mp4" # "OMARCHY - Enjoy Each Opinion Equally"
)

package_version "${PACKAGE}" "${VERSION}-${REVISION}"
rm -f "${STAGING_DIR}"/${PACKAGE}_*.deb
enter_work_dir

clone_omarchy_assets omarchy-themes-intros "${INTROS_TAG}" "${INTROS_COMMIT}" intros
# Only the names of the backgrounds, to match the clips against.
clone_omarchy_assets omarchy-themes-backgrounds "${OMARCHY_BACKGROUNDS_TAG}" \
  "${OMARCHY_BACKGROUNDS_COMMIT}" backgrounds --no-checkout
mapfile -t BACKGROUND_FILES < <(git -C backgrounds ls-tree -r --name-only HEAD)

STAGE="${WORK_DIR}/stage"
mkdir -p "${STAGE}"
cd intros
for clip in */*.mp4; do
  theme="${clip%%/*}"
  stem="$(basename "${clip}" .mp4)"
  excluded=false
  for e in "${EXCLUDED_INTROS[@]}"; do
    [[ "${clip}" == "${e}" ]] && excluded=true
  done
  # A clip for a background, or a theme, the themes package leaves out
  # (EXCLUDED_BACKGROUNDS and EXCLUDED_THEMES in common.sh) is left out too.
  [[ " ${EXCLUDED_THEMES[*]} " == *" ${theme} "* ]] && excluded=true
  for e in "${EXCLUDED_BACKGROUNDS[@]}"; do
    [[ "${e%.*}" == "${theme}/backgrounds/${stem}" ]] && excluded=true
  done
  if [[ "${excluded}" == true || "${stem,,}" == *omarchy* ]]; then
    echo "  not shipped: ${clip}"
    continue
  fi
  if [[ ! -d "${OMARCHY_THEMES_DIR}/${theme}" ]]; then
    echo "${clip} is for a theme ${OMARCHY_THEMES_TAG} doesn't have" >&2
    exit 1
  fi
  has_background=false
  for f in "${BACKGROUND_FILES[@]}"; do
    [[ "${f%.*}" == "${theme}/${stem}" ]] && has_background=true
  done
  if [[ "${has_background}" != true ]]; then
    echo "${clip} has no matching background in omarchy-themes-backgrounds ${OMARCHY_BACKGROUNDS_TAG}" >&2
    exit 1
  fi
  echo "Encoding ${clip}"
  mkdir -p "${STAGE}/${theme}/backgrounds/intros"
  # -an: intros are silent, and a stray audio track would only be dropped
  # by the player anyway.
  ffmpeg -nostdin -v error -i "${clip}" -an -vf "scale=-2:'min(1440,ih)'" \
    -c:v libvpx-vp9 -crf 32 -b:v 0 -row-mt 1 -deadline good -cpu-used 2 -pix_fmt yuv420p \
    "${STAGE}/${theme}/backgrounds/intros/${stem}.webm"
done
cd "${WORK_DIR}"
chmod -R go-w "${STAGE}"

# The player (ohmydebn-theme-intro-play, in the ohmydebn package) needs
# GStreamer's playbin and videoconvert (plugins-base), the VP9 decoder and
# aspectratiocrop (plugins-good) and gtksink (gtk3), driven from Python.
fpm -s dir \
  -t deb \
  -n ${PACKAGE} \
  -v "${VERSION}" \
  --iteration ${REVISION} \
  --package "${STAGING_DIR}/" \
  -a all \
  --maintainer "Doug Burks <https://github.com/dougburks/ohmydebn>" \
  --description "Theme intros from Omarchy packaged for OhMyDebn" \
  --url "https://ohmydebn.org" \
  --depends "ohmydebn (>= 4.13.0)" \
  --depends "ohmydebn-themes-omarchy (>= ${VERSION})" \
  --depends python3-gi \
  --depends gir1.2-gtk-3.0 \
  --depends gir1.2-gstreamer-1.0 \
  --depends gstreamer1.0-plugins-base \
  --depends gstreamer1.0-plugins-good \
  --depends gstreamer1.0-gtk3 \
  "${STAGE}/"=/usr/share/ohmydebn-themes

echo
ls -alh "${STAGING_DIR}"/${PACKAGE}_*.deb
echo
include_testing ${PACKAGE} "${STAGING_DIR}/${PACKAGE}_${VERSION}-${REVISION}_all.deb"

upload_testing
