#!/bin/bash
#
# Build every package whose build script changed since the last OhMyDebn
# release, into the testing repo, then upload the testing repo once.
#
# "Changed" means the script differs from the baseline, uncommitted edits
# included, or is new. This repo has no release tags of its own, so the
# baseline is its last commit before the newest v* tag in ../ohmydebn
# (the release the testing repo is moving on from). --since takes any
# other git ref instead. A package the testing repo already has at the
# version its script builds is left out: rebuilding it would publish
# different bytes under the same version.
#
# Usage: build-changed-packages.sh [--list] [--since <ref>] [--from <name>]
#   --list          print what would be built, in order, and build nothing
#   --since <ref>   compare against this commit of this repo instead
#   --from <name>   start at this package (as --list prints it), skipping
#                   the ones before it: to carry on after a failed build
#
# Each build runs with SKIP_UPLOAD=1, and the testing repo is uploaded
# once at the end, so rclone asks for its password once rather than once
# per package. With SKIP_UPLOAD=1 set here too, nothing is uploaded.

set -euo pipefail

BUILD_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
GIT_ROOT="$(dirname "${BUILD_DIR}")"
OHMYDEBN_DIR="${OHMYDEBN_DIR:-${GIT_ROOT}/ohmydebn}"

LIST_ONLY=false
SINCE=""
FROM=""
while [[ $# -gt 0 ]]; do
  case "$1" in
  --list) LIST_ONLY=true ;;
  --since)
    SINCE="${2:?--since needs a git ref}"
    shift
    ;;
  --from)
    FROM="${2:?--from needs a package name}"
    shift
    ;;
  -h | --help)
    sed -n '2,/^$/{s/^# \{0,1\}//;p}' "$0"
    exit 0
    ;;
  *)
    echo "Unknown option: $1 (see --help)" >&2
    exit 2
    ;;
  esac
  shift
done

cd "${BUILD_DIR}"

if [[ -z "${SINCE}" ]]; then
  # The highest version tag, not `git describe`'s nearest one: releases are
  # tagged on main after dev is merged into it, so from a dev checkout the
  # nearest reachable tag can be many releases old.
  LAST_TAG=$(git -C "${OHMYDEBN_DIR}" tag -l 'v[0-9]*' --sort=-v:refname 2>/dev/null | head -1) || true
  if [[ -z "${LAST_TAG}" ]]; then
    echo "No v* tag in ${OHMYDEBN_DIR} to compare against; pass --since <ref>" >&2
    exit 1
  fi
  TAG_DATE=$(git -C "${OHMYDEBN_DIR}" log -1 --format=%cI "${LAST_TAG}")
  SINCE=$(git rev-list -1 --before="${TAG_DATE}" HEAD)
  if [[ -z "${SINCE}" ]]; then
    echo "No commit here before ${LAST_TAG} (${TAG_DATE}); pass --since <ref>" >&2
    exit 1
  fi
  echo "Comparing against $(git log -1 --format='%h (%cs) %s' "${SINCE}"), the last commit before ohmydebn ${LAST_TAG}"
else
  git rev-parse -q --verify "${SINCE}^{commit}" >/dev/null || {
    echo "${SINCE} isn't a commit in this repo" >&2
    exit 1
  }
  echo "Comparing against $(git log -1 --format='%h (%cs) %s' "${SINCE}")"
fi

# Build scripts changed since the baseline (working tree, so uncommitted
# edits count) and new ones git doesn't track yet. A deleted script has
# nothing to run.
mapfile -t CHANGED < <(
  {
    git diff --name-only --diff-filter=d "${SINCE}" -- 'build-package-*.sh'
    git ls-files --others --exclude-standard -- 'build-package-*.sh'
  } | sed 's/^build-package-//; s/\.sh$//' | sort -u
)

# Packages that follow another's version or contents get rebuilt with it:
# OpenCode Desktop reads its VERSION from the CLI's script, and the intros
# ship only clips whose background the Omarchy themes package has.
declare -A FOLLOWS=(
  [ohmydebn-opencode-cli]=opencode-desktop
  [ohmydebn-themes-omarchy]=ohmydebn-themes-omarchy-intros
)
for name in "${CHANGED[@]}"; do
  follower="${FOLLOWS[${name}]:-}"
  if [[ -n "${follower}" && " ${CHANGED[*]} " != *" ${follower} "* ]]; then
    CHANGED+=("${follower}")
  fi
done

# The ohmydebn package itself is built by hand from the clean release
# commit (see the release steps in ohmydebn's AGENTS.md), not here.
BUILD=()
SKIPPED_OHMYDEBN=false
for name in "${CHANGED[@]}"; do
  if [[ "${name}" == ohmydebn ]]; then
    SKIPPED_OHMYDEBN=true
  else
    BUILD+=("${name}")
  fi
done

# Name order, except that the intros must come after the themes package
# they read (plain sorting puts "-intros" before ".sh"). With nothing
# to build, printf still prints an empty line, which isn't a package.
mapfile -t BUILD < <(printf '%s\n' "${BUILD[@]}" | sort -u |
  awk '$0 == "" {next} $0 == "ohmydebn-themes-omarchy-intros" {late = $0; next} {print} END {if (late) print late}')

if [[ -n "${FROM}" ]]; then
  for i in "${!BUILD[@]}"; do
    if [[ "${BUILD[$i]}" == "${FROM}" ]]; then
      BUILD=("${BUILD[@]:$i}")
      FROM=""
      break
    fi
  done
  if [[ -n "${FROM}" ]]; then
    echo "${FROM} isn't one of the packages to build; --list shows them" >&2
    exit 1
  fi
fi

# Leave out a package the testing repo already has at the version its
# script would build. Rebuilding it there would put different bytes under
# a version apt has already seen (fpm's output differs from run to run),
# and stable keeps the bytes it was first given. A script changed without
# a new version (a check added, say) needs no rebuild; to ship a change in
# the package, raise its REVISION. The version comes from the script's
# package_version line (see common.sh); a script without one (mint,
# spice-vdagent) isn't asked, since asking runs it, and is built as before.
TESTING_REPO="${TESTING_REPO:-${GIT_ROOT}/ohmydebn-packages-testing}"
# Prints the version testing has when every architecture has it: amd64
# and arm64, both of which OhMyDebn builds (reprepro lists an
# Architecture: all package under each of the repo's architectures). A
# build that failed partway can leave amd64 alone, and counting that as
# built skipped the rebuild arm64 needed.
# Usage: in_testing <package> <version, or a glob>
in_testing() {
  local listing versions
  listing=$(reprepro -b "${TESTING_REPO}" list trixie "$1" 2>/dev/null)
  grep -q '|amd64: ' <<<"${listing}" && grep -q '|arm64: ' <<<"${listing}" || return 1
  versions=$(awk '{print $NF}' <<<"${listing}" | sort -u)
  [[ -n "${versions}" && "${versions}" != *$'\n'* ]] || return 1
  # shellcheck disable=SC2053 # the version may be a glob
  [[ "${versions}" == $2 ]] || return 1
  echo "${versions}"
}
KEEP=()
IN_TESTING=()
for name in "${BUILD[@]}"; do
  script="${BUILD_DIR}/build-package-${name}.sh"
  pkg="" ver="" have=""
  if grep -q '^package_version ' "${script}"; then
    read -r pkg ver < <(PRINT_PACKAGE_VERSION=1 "${script}" </dev/null 2>/dev/null | tail -1) || true
  fi
  if [[ -n "${ver}" ]] && have=$(in_testing "${pkg}" "${ver}"); then
    IN_TESTING+=("${name} (${pkg} ${have})")
  else
    KEEP+=("${name}")
  fi
done
BUILD=("${KEEP[@]}")

if [[ ${#IN_TESTING[@]} -gt 0 ]]; then
  echo "Already in testing at the version their scripts build, so not rebuilt"
  echo "(raise a script's REVISION to ship a change to its package):"
  printf '  %s\n' "${IN_TESTING[@]}"
fi
if ! git diff --quiet "${SINCE}" -- common.sh; then
  echo "Note: common.sh changed too. That doesn't rebuild anything by itself; rebuild what it affects by hand."
fi
if [[ "${SKIPPED_OHMYDEBN}" == true ]]; then
  echo "Note: build-package-ohmydebn.sh changed; build ohmydebn by hand from the release commit."
fi

if [[ ${#BUILD[@]} -eq 0 ]]; then
  echo "No changed packages to build."
  exit 0
fi

echo "To build, in order:"
printf '  %s\n' "${BUILD[@]}"
[[ "${LIST_ONLY}" == true ]] && exit 0

BUILT=()
for name in "${BUILD[@]}"; do
  echo
  echo "################ ${name}"
  if ! SKIP_UPLOAD=1 "${BUILD_DIR}/build-package-${name}.sh" </dev/null; then
    echo
    echo "${name} failed to build. Fix it, then carry on with:" >&2
    echo "  $0 --since ${SINCE} --from ${name}" >&2
    if [[ ${#BUILT[@]} -gt 0 ]]; then
      echo "Already in the local testing repo, not uploaded: ${BUILT[*]}" >&2
    fi
    exit 1
  fi
  BUILT+=("${name}")
done

echo
echo "Built: ${BUILT[*]}"
if [[ "${SKIP_UPLOAD:-0}" == "1" ]]; then
  echo "SKIP_UPLOAD=1, not syncing testing repo to R2"
else
  echo "Uploading testing repo"
  "${BUILD_DIR}/upload-to-repo-testing.sh"
fi
