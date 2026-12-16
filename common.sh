# shellcheck shell=bash
# Sourced by build-package-*.sh and upload-to-repo-*.sh.
#
# All paths are derived from this file's location rather than the caller's
# working directory, so the scripts can be run from anywhere. Built and
# downloaded .deb files go to STAGING_DIR instead of cluttering ~/git.
# STAGING_DIR and the repo paths can be overridden from the environment
# (e.g. to test upload-to-repo-stable.sh against a copy of the repo).

BUILD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GIT_ROOT="$(dirname "${BUILD_DIR}")"
: "${STAGING_DIR:=${GIT_ROOT}/ohmydebn-packages-staging}"
: "${TESTING_REPO:=${GIT_ROOT}/ohmydebn-packages-testing}"
: "${STABLE_REPO:=${GIT_ROOT}/ohmydebn-packages}"
# Files a build creates (downloaded, extracted, compiled) are packaged
# with the mode they get here, and fpm keeps it: with a desktop's usual
# umask 0002 they were group-writable in the installed system. Files
# from a git checkout keep the checkout's own modes, so they're packaged
# from a copy instead (stage_checkout below).
umask 022

mkdir -p "${STAGING_DIR}"

# Throwaway directory, removed when the script exits (even on failure).
# TMPDIR points into it because fpm leaves empty studtmp-* dirs behind.
# In /var/tmp, on disk, rather than /tmp: /tmp can be a RAM disk, and an
# unpacked app (T3 Code's AppImage) plus fpm's copy of it overflowed one.
WORK_DIR="$(mktemp -d -p /var/tmp)"
trap 'rm -rf "${WORK_DIR}"' EXIT
export TMPDIR="${WORK_DIR}"

# Every build script's downloads go through this. A stalled connection
# otherwise waits out wget's 15-minute default read timeout (with no connect
# timeout at all) in silence, since the scripts use -q; time out and retry
# instead. When it still fails, -q means wget says nothing either, and set -e
# then ends the build with no word of why, so name the download that failed.
wget() {
  local status=0 arg url=""
  command wget --timeout=30 --tries=3 "$@" || status=$?
  if [ "${status}" -ne 0 ]; then
    for arg in "$@"; do
      [[ "${arg}" == http://* || "${arg}" == https://* ]] && url="${arg}"
    done
    echo "Download failed (wget exit ${status}): ${url:-$*}" >&2
  fi
  return "${status}"
}

# After a GitHub API request failed: says so when the reason is GitHub's
# limit on requests without a login (60 an hour per address), which a
# day's builds plus checking releases can use up. The failure alone shows
# only wget's exit 8 and the release's address, which looks like a
# missing release. Asking for the limit doesn't count against it.
github_rate_limit_note() {
  local limit remaining reset
  limit=$(command wget -q -O - --timeout=10 --tries=1 https://api.github.com/rate_limit 2>/dev/null) || return 0
  read -r remaining reset < <(jq -r '.rate | "\(.remaining) \(.reset)"' <<<"${limit}" 2>/dev/null) || return 0
  if [[ "${remaining}" == 0 && "${reset}" =~ ^[0-9]+$ ]]; then
    echo "GitHub's API limit for this machine is used up (60 requests an hour without a login). It resets at $(date -d "@${reset}" '+%-I:%M %p'); build again then." >&2
  fi
}

# Download a GitHub release asset into the current directory and check it
# against the sha256 digest GitHub publishes for it.
# Usage: download_verified <owner/repo> <tag> <asset>
download_verified() {
  local repo="$1" tag="$2" asset="$3" release digest
  if ! release=$(wget -q -O - "https://api.github.com/repos/${repo}/releases/tags/${tag}"); then
    github_rate_limit_note
    exit 1
  fi
  digest=$(jq -r --arg name "${asset}" '.assets[] | select(.name == $name) | .digest' <<<"${release}")
  if [[ ! "${digest}" =~ ^sha256:[0-9a-f]{64}$ ]]; then
    echo "No sha256 digest published for ${repo} ${tag} ${asset}" >&2
    exit 1
  fi
  wget -q "https://github.com/${repo}/releases/download/${tag}/${asset}"
  echo "${digest#sha256:}  ${asset}" | sha256sum -c -
}

# Copy a git checkout (without its .git) into WORK_DIR, with group and
# other write removed, and set STAGED_DIR to the copy. Packages are built
# from the copy because fpm keeps each file's mode, and a checkout made
# under a desktop's umask 0002 is group-writable throughout.
# The copy is of the working tree, so it stops unless the checkout (just
# the given directory, for one inside a larger repo like ohmydebn/themes)
# matches its commit: uncommitted edits and untracked scratch files would
# otherwise ship in the package. Ignored files don't count, which lets
# ohmydebn's build-time cache/ through.
# Usage: stage_checkout <checkout dir> <name>
stage_checkout() {
  local status
  if ! status=$(git -C "$1" status --porcelain --untracked-files=all -- .); then
    echo "$1 isn't a git checkout" >&2
    exit 1
  fi
  if [[ -n "${status}" ]]; then
    echo "$1 has changes that aren't committed; commit or remove them first:" >&2
    git -C "$1" status --short --untracked-files=all -- . >&2
    exit 1
  fi
  STAGED_DIR="${WORK_DIR}/checkout/$2"
  mkdir -p "${STAGED_DIR}"
  tar -C "$1" --exclude=./.git -cf - . | tar -C "${STAGED_DIR}" -xf -
  chmod -R go-w "${STAGED_DIR}"
}

# The Omarchy release the Omarchy themes are packaged from. The themes come
# from the omarchy checkout next to this repo as it stands, so without this
# a `git pull` there quietly packaged whatever its branch had reached (a
# release candidate's renamed backgrounds and replaced themes, say). The
# intros package checks it too: it ships clips only for the themes this
# release has. To move to a new release, check out its tag in the omarchy
# checkout and change both: the commit pins the content (git checks every
# object against its hash), since a tag can be moved or re-pushed after
# the theme diff it points at was reviewed.
OMARCHY_THEMES_TAG="v4.6.0"
OMARCHY_THEMES_COMMIT="1b37ae97a9c2f52ed8ad156182f6b6505175d10e"
# Since Omarchy 4.6 the backgrounds aren't in the omarchy repo but in
# omacom/omarchy-themes-backgrounds (<theme>/<file>), released on its own
# with date tags. The themes package ships them from this tag and commit,
# and the intros package ships a clip only for a background it has.
# shellcheck disable=SC2034 # used by the scripts that source this
OMARCHY_BACKGROUNDS_TAG="v2026.12.01"
# shellcheck disable=SC2034 # used by the scripts that source this
OMARCHY_BACKGROUNDS_COMMIT="9296ce85bd77913e15ec20176d72e6d57d698295"
# Where Omarchy's repositories are cloned from (tests point it elsewhere).
: "${OMARCHY_GIT_BASE:=https://github.com/omacom}"

# Images that say "Omarchy", which would confuse OhMyDebn users, aren't
# shipped: the backgrounds showing the OMARCHY wordmark (all named
# *omarchy*, plus the ones listed below, which aren't) and the lock-screen
# images (unlock.png, preview-unlock.png), which OhMyDebn never displays and
# which nearly all show it. Each theme keeps at least one background. A new
# Omarchy theme's wordmark background that isn't named *omarchy* has to be
# added to the list - check the "not shipped" lines the themes script
# prints. Both Omarchy packages apply these lists: the themes script leaves
# the images out, and the intros script leaves out the clip of any
# background (or theme) left out here.
# shellcheck disable=SC2034 # used by the scripts that source this
EXCLUDED_BACKGROUNDS=(
  "lumon/backgrounds/02-opinions-equally.webp" # "OMARCHY - Enjoy Each Opinion Equally"
  # A recolor of one of Starship's SpaceX photographs (see below).
  "tokyo-night/backgrounds/0-liftoff.webp"
)
# Themes not shipped at all. Starship's backgrounds are SpaceX launch
# photographs that, as Omarchy's commit adding the theme says, "remain
# copyright SpaceX and are not covered by MIT", so OhMyDebn can't
# redistribute them. The theme they come from (erikrjohansson/omarchy-
# starship-to-orbit-theme) took them from SpaceX's account on X, and its
# notices say "SpaceX retains all rights to the original photographs."
#
# Anduril BlueChip is Anduril's own company theme: its backgrounds and intro
# are Anduril's imagery (its Fury aircraft among them), and Omarchy offers it
# only on Anduril's hardware (the theme's hardware file says so).
# shellcheck disable=SC2034 # used by the scripts that source this
EXCLUDED_THEMES=(starship anduril-bluechip)

# Stop unless the omarchy checkout is at OMARCHY_THEMES_TAG, which must
# still be OMARCHY_THEMES_COMMIT, with nothing in themes/ changed or added
# since.
# Usage: require_omarchy_checkout <omarchy checkout dir>
require_omarchy_checkout() {
  local dir="$1" tag_commit
  if ! tag_commit=$(git -C "${dir}" rev-parse -q --verify "refs/tags/${OMARCHY_THEMES_TAG}^{commit}"); then
    echo "${dir} has no tag ${OMARCHY_THEMES_TAG}; run: git -C ${dir} fetch --tags" >&2
    exit 1
  fi
  if [[ "${tag_commit}" != "${OMARCHY_THEMES_COMMIT}" ]]; then
    echo "${OMARCHY_THEMES_TAG} is no longer ${OMARCHY_THEMES_COMMIT} but ${tag_commit};" >&2
    echo "review what changed in themes/ before updating OMARCHY_THEMES_COMMIT in common.sh" >&2
    exit 1
  fi
  if [[ "$(git -C "${dir}" rev-parse HEAD)" != "${tag_commit}" ]]; then
    echo "${dir} is at $(git -C "${dir}" describe --tags --always HEAD), not ${OMARCHY_THEMES_TAG}" >&2
    echo "Run: git -C ${dir} checkout ${OMARCHY_THEMES_TAG} (or change OMARCHY_THEMES_TAG in common.sh)" >&2
    exit 1
  fi
  if [[ -n "$(git -C "${dir}" status --porcelain --untracked-files=all -- themes)" ]]; then
    echo "${dir}/themes has changes not in ${OMARCHY_THEMES_TAG}:" >&2
    git -C "${dir}" status --short --untracked-files=all -- themes >&2
    exit 1
  fi
}

# Clone one of Omarchy's asset repositories (omarchy-themes-backgrounds,
# omarchy-themes-intros) at its pinned tag into <dir>, and stop unless the
# tag is still the commit that was reviewed. Further arguments go to git
# clone: --no-checkout lists the files without downloading them.
# Usage: clone_omarchy_assets <repo> <tag> <commit> <dir> [git clone args]
clone_omarchy_assets() {
  local repo="$1" tag="$2" commit="$3" dir="$4" head
  shift 4
  git -c advice.detachedHead=false clone -q --depth 1 --branch "${tag}" --filter=blob:none "$@" \
    "${OMARCHY_GIT_BASE}/${repo}.git" "${dir}"
  head=$(git -C "${dir}" rev-parse HEAD)
  if [[ "${head}" != "${commit}" ]]; then
    echo "${repo} ${tag} is no longer ${commit} but ${head};" >&2
    echo "review what changed in it before updating its pinned commit" >&2
    exit 1
  fi
}

# Clone a repository at its pinned tag, with its submodules, into <dir>,
# and stop unless the tag is still the commit that was reviewed: GitHub
# publishes no digest for a tag, a tag can be moved, and a tag's source
# tarball leaves submodules out. The submodules come at the commits the
# tagged commit records, so pinning it pins them too.
# Usage: clone_pinned <url> <tag> <commit> <dir>
clone_pinned() {
  local url="$1" tag="$2" commit="$3" dir="$4" head
  git -c advice.detachedHead=false clone -q --depth 1 --branch "${tag}" \
    --recurse-submodules --shallow-submodules "${url}" "${dir}"
  head=$(git -C "${dir}" rev-parse HEAD)
  if [[ "${head}" != "${commit}" ]]; then
    echo "${url} ${tag} is no longer ${commit} but ${head};" >&2
    echo "check what changed before updating its pinned commit" >&2
    exit 1
  fi
}

# Zig, which Ghostty's terminal library needs to build (herdr-core and
# herdr-app vendor Ghostty and build it with zig from their build.rs), at
# the exact version Ghostty asks for. Debian has no Zig, so it comes from
# ziglang.org, checked against the digest ziglang.org publishes for it
# (https://ziglang.org/download/index.json). It runs on the amd64 build
# machine and cross-compiles for arm64 itself.
ZIG_VERSION="0.16.0"
ZIG_SHA256="70e49664a74374b48b51e6f3fdfbf437f6395d42509050588bd49abe52ba3d00"

# Put the pinned Zig on PATH. Its cache stays where Zig keeps it by
# default (~/.cache/zig), not in WORK_DIR: Ghostty's build fetches its own
# dependencies (some from Codeberg, which has outages), and a cache that
# outlives the build fetches each once. Zig checks each download against
# the hash pinned in Ghostty's build.zig.zon and files it under that
# hash, so the cache holds only what passed that check.
# Usage: use_zig
use_zig() {
  local name="zig-x86_64-linux-${ZIG_VERSION}"
  if [[ ! -x "${WORK_DIR}/${name}/zig" ]]; then
    echo "Downloading Zig ${ZIG_VERSION}"
    wget -q -O "${WORK_DIR}/${name}.tar.xz" "https://ziglang.org/download/${ZIG_VERSION}/${name}.tar.xz"
    echo "${ZIG_SHA256}  ${WORK_DIR}/${name}.tar.xz" | sha256sum -c --quiet -
    tar -xJf "${WORK_DIR}/${name}.tar.xz" -C "${WORK_DIR}"
    rm -f "${WORK_DIR}/${name}.tar.xz"
  fi
  export PATH="${WORK_DIR}/${name}:${PATH}"
}

# Name the package and the version this build makes, before it downloads
# or removes anything. With PRINT_PACKAGE_VERSION=1 it prints
# "<package> <version>" and stops there: build-changed-packages.sh asks,
# and skips a package testing already has at that version, since a
# rebuild would publish different bytes under a version apt has seen.
# The version may be a glob (LocalSend's ends in upstream's build number).
# Usage: package_version <package> <version>
package_version() {
  if [[ "${PRINT_PACKAGE_VERSION:-}" == 1 ]]; then
    echo "$1 $2"
    exit 0
  fi
}

# Switch to WORK_DIR for downloads and extracted files.
enter_work_dir() {
  cd "${WORK_DIR}" || exit 1
}

# Replace a package in the testing repo with the given .deb file(s).
# Usage: include_testing <package> <deb>...
include_testing() {
  local pkg="$1" deb
  shift
  # Every file checked first: removing the old version and then failing on
  # a missing one (an architecture's build that didn't happen) left the
  # package out of testing altogether.
  for deb in "$@"; do
    if [[ ! -f "${deb}" ]]; then
      echo "include_testing: ${deb} not found; ${pkg} left as it is in testing" >&2
      return 1
    fi
  done
  reprepro -b "${TESTING_REPO}" remove trixie "${pkg}"
  for deb in "$@"; do
    reprepro -b "${TESTING_REPO}" includedeb trixie "${deb}"
  done
}

# rclone's config is encrypted, and every rclone run asked for its password:
# twice per upload once the backup below was added. Asked here once and
# handed to rclone the way it documents, in RCLONE_CONFIG_PASS. Not asked
# when the shell already gives rclone the password (see README.md).
#
# A password exported in the shell is taken out of the environment as soon
# as a script loads this, and given back only to rclone: build steps run
# third-party code (cargo build scripts, Zig's fetches, plugin build hooks,
# Mason, fpm), and with the rclone config the password is write access to
# the public buckets. RCLONE_PASSWORD_COMMAND, which README.md recommends,
# never puts it in the environment at all.
if [ -n "${RCLONE_CONFIG_PASS:-}" ]; then
  OHMYDEBN_RCLONE_PASS="${RCLONE_CONFIG_PASS}"
  unset RCLONE_CONFIG_PASS
fi
rclone_config_pass() {
  if [ -n "${OHMYDEBN_RCLONE_PASS:-}" ]; then
    export RCLONE_CONFIG_PASS="${OHMYDEBN_RCLONE_PASS}"
    return
  fi
  [ -n "${RCLONE_CONFIG_PASS:-}${RCLONE_PASSWORD_COMMAND:-}" ] && return
  grep -q '^# Encrypted rclone configuration File' "$(rclone config file | tail -1)" 2>/dev/null || return 0
  read -rsp "Enter rclone configuration password: " RCLONE_CONFIG_PASS
  echo
  export RCLONE_CONFIG_PASS
}

# Copy a repo's conf/ and db/ (reprepro's configuration and package
# database) to the private backup bucket, in a folder of their own per
# upload. They're kept out of the public buckets, and without them the
# repo could only be rebuilt by re-including every deb by hand. Dated
# copies rather than one synced copy, so a damaged database can't
# overwrite the last good one; each is well under 1 MB.
# Usage: backup_reprepro <repo dir> <name in the bucket>
REPREPRO_BACKUP_BUCKET=ohmydebn-reprepro-backup
backup_reprepro() {
  rclone copy "$1" "r2:${REPREPRO_BACKUP_BUCKET}/$2/$(date -u +%Y%m%dT%H%M%SZ)" \
    --include "/conf/**" \
    --include "/db/**" \
    --s3-no-check-bucket \
    --s3-no-head \
    --no-update-modtime
}

# Sync the testing repo to R2 unless SKIP_UPLOAD=1.
# Called once at the end of each build-package-*.sh.
upload_testing() {
  if [ "${SKIP_UPLOAD:-0}" = "1" ]; then
    echo
    echo "SKIP_UPLOAD=1, not syncing testing repo to R2"
    return
  fi
  echo
  echo "Uploading testing repo"
  # The password from the shell, if one was set, for the upload alone.
  if [ -n "${OHMYDEBN_RCLONE_PASS:-}" ]; then
    RCLONE_CONFIG_PASS="${OHMYDEBN_RCLONE_PASS}" "${BUILD_DIR}/upload-to-repo-testing.sh"
  else
    "${BUILD_DIR}/upload-to-repo-testing.sh"
  fi
}
