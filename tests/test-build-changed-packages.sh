#!/bin/bash
#
# Tests for build-changed-packages.sh: which build scripts it picks as
# changed since the last ohmydebn release, the order it runs them in, the
# packages that follow another (OpenCode Desktop, the Omarchy intros),
# leaving out packages testing already has at their version,
# --from, and that it uploads once, only after every build succeeded.
# Each case runs a copy of the script in a scratch git repository whose
# build-package-*.sh and upload-to-repo-testing.sh only log their names,
# beside a scratch ohmydebn repository holding the release tag.
# Usage: tests/test-build-changed-packages.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH}"' EXIT
PASS=0
FAIL=0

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

new_repo() {
  git init -q "$1"
  git -C "$1" config user.email test@example.com
  git -C "$1" config user.name test
  git -C "$1" config commit.gpgSign false
  git -C "$1" config tag.gpgSign false
}

commit_at() {
  GIT_AUTHOR_DATE="$2" GIT_COMMITTER_DATE="$2" git -C "$1" commit -qam "$3" "${@:4}"
}

# A build script that logs its name and the SKIP_UPLOAD it was given, and
# fails when its name is in FAIL_BUILD. Like a real one, it names its
# package (pkg-<name>, so script and package names differ) and version
# (from VERSIONS, 1.0 by default) and stops there when asked, or fails
# when its name is in FAIL_QUERY. With "noversion" it has no
# package_version line, like mint's and spice-vdagent's scripts.
fake_build() {
  local version_line='package_version "pkg-${name}" "${ver:-1.0}"'
  [[ "${2:-}" == noversion ]] && version_line=""
  cat >"${BUILD}/build-package-$1.sh" <<EOF
#!/bin/bash
name=\$(basename "\$0" .sh)
name=\${name#build-package-}
package_version() {
  [[ "\${PRINT_PACKAGE_VERSION:-}" == 1 ]] || return 0
  [[ " \${FAIL_QUERY:-} " == *" \${name} "* ]] && exit 1
  echo "\$1 \$2"
  exit 0
}
ver=\$(awk -v n="\${name}" '\$1 == n {print \$2}' "\${VERSIONS}")
${version_line}
echo "build \${name} SKIP_UPLOAD=\${SKIP_UPLOAD:-}" >>"\${LOG}"
[[ " \${FAIL_BUILD:-} " == *" \${name} "* ]] && exit 1
exit 0
EOF
  chmod +x "${BUILD}/build-package-$1.sh"
}

OHMYDEBN="${SCRATCH}/ohmydebn"
BUILD="${SCRATCH}/ohmydebn-package-build"
LOG="${SCRATCH}/log"
VERSIONS="${SCRATCH}/versions"
TESTING="${SCRATCH}/testing"
export LOG VERSIONS TESTING
: >"${VERSIONS}"
: >"${TESTING}"

# reprepro, answering `reprepro -b <repo> list trixie <package>` from
# TESTING's "<package> <version> <arch>" lines.
mkdir "${SCRATCH}/bin"
cat >"${SCRATCH}/bin/reprepro" <<'EOF'
#!/bin/bash
[[ "$3 $4" == "list trixie" ]] || exit 2
awk -v p="$5" '$1 == p {print "trixie|main|" $3 ": " $1 " " $2}' "${TESTING}"
EOF
chmod +x "${SCRATCH}/bin/reprepro"
PATH="${SCRATCH}/bin:${PATH}"

new_repo "${OHMYDEBN}"
echo 1.0.0 >"${OHMYDEBN}/VERSION"
git -C "${OHMYDEBN}" add VERSION
commit_at "${OHMYDEBN}" "2026-01-10T12:00:00Z" release
git -C "${OHMYDEBN}" tag v1.0.0

new_repo "${BUILD}"
cp "${TESTS_DIR}/../build-changed-packages.sh" "${BUILD}/"
printf '#!/bin/bash\necho upload >>"${LOG}"\n' >"${BUILD}/upload-to-repo-testing.sh"
chmod +x "${BUILD}/upload-to-repo-testing.sh"
echo "# common" >"${BUILD}/common.sh"
for p in crush starship ohmydebn ohmydebn-opencode-cli opencode-desktop \
  ohmydebn-themes-omarchy ohmydebn-themes-omarchy-intros gum; do
  fake_build "${p}"
done
git -C "${BUILD}" add -A
commit_at "${BUILD}" "2026-01-05T12:00:00Z" "before the release"

# Changed after the release: crush (committed), the OpenCode CLI and the
# Omarchy themes (uncommitted), ohmydebn's own script, and a new script.
echo "# v2" >>"${BUILD}/build-package-crush.sh"
commit_at "${BUILD}" "2026-01-15T12:00:00Z" "update crush"
echo "# v2" >>"${BUILD}/build-package-ohmydebn-opencode-cli.sh"
echo "# v2" >>"${BUILD}/build-package-ohmydebn-themes-omarchy.sh"
echo "# v2" >>"${BUILD}/build-package-ohmydebn.sh"
fake_build velo noversion

run() {
  : >"${LOG}"
  (cd "${SCRATCH}" && OHMYDEBN_DIR="${OHMYDEBN}" "${BUILD}/build-changed-packages.sh" "$@" </dev/null 2>&1)
  echo "exit $?"
  echo "--- log"
  cat "${LOG}"
}

echo "=== build-changed-packages.sh ==="

got=$(run --list)
order=$'  crush\n  ohmydebn-opencode-cli\n  ohmydebn-themes-omarchy\n  opencode-desktop\n  velo\n  ohmydebn-themes-omarchy-intros'
expect "--list: changed, uncommitted, new and following packages, intros last" 0 "${order}" "${got}"
expect "--list: compares against the last commit before the tag" 0 "before the release" "${got}"
expect "--list: says ohmydebn is built by hand" 0 "build ohmydebn by hand" "${got}"
expect_not "--list: an unchanged script isn't listed" "  gum" "${got}"
expect_not "--list: builds nothing" "build " "$(sed -n '/^--- log/,$p' <<<"${got}")"

got=$(run)
expect "run: builds in order with SKIP_UPLOAD=1, then uploads once" 0 \
  $'--- log\nbuild crush SKIP_UPLOAD=1\nbuild ohmydebn-opencode-cli SKIP_UPLOAD=1\nbuild ohmydebn-themes-omarchy SKIP_UPLOAD=1\nbuild opencode-desktop SKIP_UPLOAD=1\nbuild velo SKIP_UPLOAD=1\nbuild ohmydebn-themes-omarchy-intros SKIP_UPLOAD=1\nupload' "${got}"
expect_not "run: never builds ohmydebn itself" "build ohmydebn SKIP" "${got}"

got=$(SKIP_UPLOAD=1 run)
expect "run with SKIP_UPLOAD=1: doesn't upload" 0 "not syncing" "${got}"
expect_not "run with SKIP_UPLOAD=1: no upload logged" "upload" "$(sed -n '/^--- log/,$p' <<<"${got}")"

got=$(FAIL_BUILD=ohmydebn-themes-omarchy run)
expect "failure: stops and says how to carry on" 1 "--from ohmydebn-themes-omarchy" "${got}"
expect "failure: names what's built but not uploaded" 1 "not uploaded: crush ohmydebn-opencode-cli" "${got}"
expect_not "failure: builds nothing after it" "build opencode-desktop" "${got}"
expect_not "failure: doesn't upload" $'\nupload' "${got}"

got=$(run --from opencode-desktop)
expect "--from: starts at the named package" 0 \
  $'--- log\nbuild opencode-desktop SKIP_UPLOAD=1\nbuild velo' "${got}"
expect_not "--from: skips the ones before it" "build crush" "${got}"

got=$(run --from gum)
expect "--from: an unlisted package is refused" 1 "isn't one of the packages to build" "${got}"

got=$(run --list --since HEAD)
expect "--since: compares against the given ref" 0 $'  ohmydebn-opencode-cli\n  ohmydebn-themes-omarchy\n  opencode-desktop\n  velo' "${got}"
expect_not "--since HEAD: crush's committed change doesn't count" "  crush" "${got}"

# Nothing changed but ohmydebn's own script, then nothing at all.
git -C "${BUILD}" stash push -q -- build-package-ohmydebn-opencode-cli.sh build-package-ohmydebn-themes-omarchy.sh
mv "${BUILD}/build-package-velo.sh" "${SCRATCH}/velo.sh"
got=$(run --since HEAD)
expect "only ohmydebn changed: nothing to build" 0 "No changed packages to build." "${got}"
expect_not "only ohmydebn changed: nothing uploaded" $'\nupload' "${got}"
git -C "${BUILD}" stash push -q -- build-package-ohmydebn.sh
got=$(run --since HEAD)
expect "nothing changed: nothing to build" 0 "No changed packages to build." "${got}"
expect_not "nothing changed: no error about a nameless script" "build-package-.sh" "${got}"
git -C "${BUILD}" stash pop -q
git -C "${BUILD}" stash pop -q
mv "${SCRATCH}/velo.sh" "${BUILD}/build-package-velo.sh"

got=$(OHMYDEBN_DIR="${SCRATCH}/nowhere" bash -c '"$1" --list </dev/null 2>&1; echo "exit $?"' _ "${BUILD}/build-changed-packages.sh")
expect "no ohmydebn tag: asks for --since" 1 "pass --since" "${got}"

# A newer release tagged on another branch (main, after merging dev) while
# the checkout is on dev, where git describe would still find v1.0.0; and
# an older v0.9.0 tagged later, which mustn't win by date.
git -C "${OHMYDEBN}" checkout -q -b main
commit_at "${OHMYDEBN}" "2026-01-20T12:00:00Z" "merge dev" --allow-empty
git -C "${OHMYDEBN}" tag v1.1.0
git -C "${OHMYDEBN}" checkout -q -b dev v1.0.0
commit_at "${OHMYDEBN}" "2026-01-25T12:00:00Z" "older tag, made later" --allow-empty
git -C "${OHMYDEBN}" tag v0.9.0
got=$(run --list)
expect "newest release tag on another branch: compares against it" 0 "the last commit before ohmydebn v1.1.0" "${got}"
expect_not "newest release tag: crush, changed before it, isn't listed" "  crush" "${got}"

# Packages testing already has, compared against the first commit so the
# same scripts count as changed as above. crush at the version its script
# builds: left out. The themes at a glob version (LocalSend's form): left
# out, while the intros, newer than testing's, are built. The OpenCode CLI
# at its version for one architecture only: built. OpenCode Desktop,
# whose script can't say its version: built. velo, whose script names no
# version, is built without being asked (asking would run it).
FIRST=$(git -C "${BUILD}" rev-list --max-parents=0 HEAD)
printf '%s\n' "ohmydebn-themes-omarchy 4.5.0+*" "ohmydebn-themes-omarchy-intros 4.5.0-2" \
  "ohmydebn-opencode-cli 2.0" >"${VERSIONS}"
# An Architecture: all package is listed under each of the repo's
# architectures, as reprepro lists it.
printf '%s\n' "pkg-crush 1.0 amd64" "pkg-crush 1.0 arm64" \
  "pkg-ohmydebn-themes-omarchy 4.5.0+65 amd64" "pkg-ohmydebn-themes-omarchy 4.5.0+65 arm64" \
  "pkg-ohmydebn-themes-omarchy 4.5.0+65 armhf" \
  "pkg-ohmydebn-themes-omarchy-intros 4.5.0-1 amd64" "pkg-ohmydebn-themes-omarchy-intros 4.5.0-1 arm64" \
  "pkg-ohmydebn-opencode-cli 2.0 amd64" "pkg-ohmydebn-opencode-cli 1.9 arm64" \
  "pkg-opencode-desktop 1.0 amd64" >"${TESTING}"
got=$(FAIL_QUERY=opencode-desktop run --list --since "${FIRST}")
expect "in testing: names what's left out, at testing's version" 0 \
  $'  crush (pkg-crush 1.0)\n  ohmydebn-themes-omarchy (pkg-ohmydebn-themes-omarchy 4.5.0+65)\n' "${got}"
expect "in testing: lists the rest" 0 \
  $'To build, in order:\n  ohmydebn-opencode-cli\n  opencode-desktop\n  velo\n  ohmydebn-themes-omarchy-intros\nexit 0' "${got}"
expect_not "in testing: a script without package_version isn't run to ask" "build velo" "${got}"
got=$(FAIL_QUERY=opencode-desktop run --since "${FIRST}")
expect "in testing: a run builds only the rest" 0 \
  $'--- log\nbuild ohmydebn-opencode-cli SKIP_UPLOAD=1\nbuild opencode-desktop SKIP_UPLOAD=1\nbuild velo SKIP_UPLOAD=1\nbuild ohmydebn-themes-omarchy-intros SKIP_UPLOAD=1\nupload' "${got}"
: >"${VERSIONS}"
for p in pkg-crush pkg-ohmydebn-opencode-cli pkg-opencode-desktop pkg-ohmydebn-themes-omarchy \
  pkg-ohmydebn-themes-omarchy-intros; do
  printf '%s 1.0 amd64\n%s 1.0 arm64\n' "${p}" "${p}"
done >"${TESTING}"
got=$(run --list --since "${FIRST}" --from opencode-desktop)
expect "--from a package left out as in testing: still accepted" 0 $'To build, in order:\n  velo\nexit 0' "${got}"
: >"${TESTING}"

# crush at the version its script builds, but only for amd64 (a build that
# failed partway): built, not left out as already in testing.
printf '%s\n' "pkg-crush 1.0 amd64" >"${TESTING}"
got=$(run --list --since "${FIRST}")
expect_not "in testing for amd64 only: not left out" "  crush (pkg-crush 1.0)" "${got}"
expect "in testing for amd64 only: built" 0 "  crush" "${got}"
: >"${TESTING}"

echo "# changed" >>"${BUILD}/common.sh"
got=$(run --list)
expect "common.sh changed: says so" 0 "common.sh changed too" "${got}"

echo
echo "${PASS} passed, ${FAIL} failed"
[[ ${FAIL} -eq 0 ]]
