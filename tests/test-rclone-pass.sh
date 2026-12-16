#!/bin/bash
#
# Tests that an rclone password exported in the shell (RCLONE_CONFIG_PASS)
# reaches rclone but not the build steps. They run third-party code (cargo
# build scripts, Zig's fetches, plugin build hooks, Mason, fpm), and with
# the rclone config the password is write access to the public buckets.
# common.sh takes it out of the environment when it's loaded,
# rclone_config_pass gives it back for rclone, and upload_testing passes it
# to the upload script alone. STAGING_DIR points into scratch space, and a
# stand-in upload script records what it was given, so nothing real is
# touched or uploaded.
# Usage: tests/test-rclone-pass.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRATCH="$(mktemp -d)"
trap 'rm -rf "${SCRATCH}"' EXIT
PASS=0
FAIL=0

expect() {
  local name="$1" want="$2" got="$3"
  if [[ "${got}" == "${want}" ]]; then
    echo "  ok - ${name}"
    PASS=$((PASS + 1))
  else
    echo "  FAIL - ${name}"
    echo "    expected: ${want}"
    echo "    actual:   ${got}"
    FAIL=$((FAIL + 1))
  fi
}

echo "=== common.sh: the rclone password stays out of build steps ==="

# A copy of the repo layout whose upload script reports what it received.
mkdir -p "${SCRATCH}/build" "${SCRATCH}/staging"
cp "${TESTS_DIR}/../common.sh" "${SCRATCH}/build/"
cat >"${SCRATCH}/build/upload-to-repo-testing.sh" <<'EOF'
#!/bin/bash
echo "upload got [${RCLONE_CONFIG_PASS:-}]"
EOF
chmod +x "${SCRATCH}/build/upload-to-repo-testing.sh"

GOT=$(cd "${SCRATCH}" && RCLONE_CONFIG_PASS=secret STAGING_DIR="${SCRATCH}/staging" bash -c '
  source build/common.sh >/dev/null 2>&1
  echo "build step sees [$(bash -c "echo \${RCLONE_CONFIG_PASS:-}")]"
  BUILD_DIR="$PWD/build" upload_testing | grep "^upload got"
  rclone_config_pass
  echo "rclone gets [${RCLONE_CONFIG_PASS:-}]"
')

expect "a build step doesn't see it" "build step sees []" "$(sed -n 1p <<<"${GOT}")"
expect "the upload script gets it" "upload got [secret]" "$(sed -n 2p <<<"${GOT}")"
expect "rclone_config_pass gives it back for rclone" "rclone gets [secret]" "$(sed -n 3p <<<"${GOT}")"

echo
echo "${PASS}/$((PASS + FAIL)) passed"
[[ ${FAIL} -eq 0 ]]
