#!/bin/bash
#
# Tests for clone_omarchy_assets in common.sh, which the Omarchy theme
# build scripts use to fetch Omarchy's backgrounds and intros repositories
# at their pinned tags: it must stop unless the tag is still the commit that
# was reviewed (a tag can be moved after its diff was read). A scratch git
# repository stands in for the asset repository (OMARCHY_GIT_BASE points at
# it), and STAGING_DIR points into scratch space so sourcing common.sh
# touches nothing real.
# Usage: tests/test-clone-omarchy-assets.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH}"' EXIT
PASS=0
FAIL=0

# Clones into a fresh directory each time, from a fresh shell (the check
# exits on failure; set -e as in the build scripts), then prints the exit
# status and the clone's files.
# Usage: clone <tag> <commit> [git clone args]
clone() {
  local dest
  dest=$(mktemp -u -p "${SCRATCH}" clone-XXXXXX)
  STAGING_DIR="${SCRATCH}/staging" OMARCHY_GIT_BASE="file://${SCRATCH}" bash -c '
    set -euo pipefail
    source "$1/../common.sh"
    clone_omarchy_assets assets "$2" "$3" "$4" "${@:5}"
  ' _ "${TESTS_DIR}" "$1" "$2" "${dest}" "${@:3}" 2>&1
  echo "exit $?"
  if [[ -d "${dest}" ]]; then
    (cd "${dest}" && find . -path ./.git -prune -o -type f -print | sort)
  fi
}

expect() {
  local name="$1" want_exit="$2" want_text="$3" got="$4"
  if [[ "${got}" == *"exit ${want_exit}"* && "${got}" == *"${want_text}"* ]]; then
    echo "  ok - ${name}"
    PASS=$((PASS + 1))
  else
    echo "  FAIL - ${name}"
    sed 's/^/      /' <<<"${got}"
    FAIL=$((FAIL + 1))
  fi
}

expect_not() {
  local name="$1" unwanted="$2" got="$3"
  if [[ "${got}" != *"${unwanted}"* ]]; then
    echo "  ok - ${name}"
    PASS=$((PASS + 1))
  else
    echo "  FAIL - ${name}"
    sed 's/^/      /' <<<"${got}"
    FAIL=$((FAIL + 1))
  fi
}

# An asset repository with a release tagged, then a later commit.
REPO="${SCRATCH}/assets.git"
git init -q "${REPO}"
git -C "${REPO}" config user.email test@example.com
git -C "${REPO}" config user.name test
git -C "${REPO}" config tag.gpgSign false
git -C "${REPO}" config commit.gpgSign false
git -C "${REPO}" config uploadpack.allowFilter true
mkdir -p "${REPO}/nord"
echo one >"${REPO}/nord/0-city-view.webp"
git -C "${REPO}" add -A
git -C "${REPO}" commit -qm release
git -C "${REPO}" tag v2026.12.01
RELEASE_COMMIT=$(git -C "${REPO}" rev-parse HEAD)
echo two >"${REPO}/nord/1-black-moon.jpg"
git -C "${REPO}" add -A
git -C "${REPO}" commit -qm later

echo "=== clone_omarchy_assets ==="

got=$(clone v2026.12.01 "${RELEASE_COMMIT}")
expect "the pinned tag at its commit: cloned" 0 "./nord/0-city-view.webp" "${got}"
expect_not "the pinned tag: nothing from after it" "1-black-moon" "${got}"

got=$(clone v2026.12.01 "${RELEASE_COMMIT}" --no-checkout)
expect "--no-checkout: cloned without the files" 0 "exit 0" "${got}"
expect_not "--no-checkout: no files checked out" "0-city-view" "${got}"

got=$(clone v2026.12.99 "${RELEASE_COMMIT}")
expect_not "a tag that doesn't exist: fails" "exit 0" "${got}"

git -C "${REPO}" tag -f v2026.12.01 HEAD >/dev/null
got=$(clone v2026.12.01 "${RELEASE_COMMIT}")
expect "the tag moved off the pinned commit: stops" 1 "assets v2026.12.01 is no longer ${RELEASE_COMMIT}" "${got}"

echo
echo "${PASS}/$((PASS + FAIL)) passed"
[[ ${FAIL} -eq 0 ]]
