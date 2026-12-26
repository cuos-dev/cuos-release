#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# tool.sh as a whole, with docker as a stub: the build log is traced, and no
# secret of the configuration may be in it - nor on the terminal, where the end
# of the log goes when a build fails.

SRC_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
# shellcheck source=lib-test.sh
source "${SRC_DIR}/lib-test.sh"

WORK_DIR="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '${WORK_DIR}'" EXIT
mkdir -p "${WORK_DIR}/bin" "${WORK_DIR}/home/.docker"
echo '{}' >"${WORK_DIR}/home/.docker/config.json"

# No digest known, so the check of the pin has nothing to compare: BUILD=1
# skips the pull.
cat >"${WORK_DIR}/bin/docker" <<'EOF'
#!/bin/bash
[[ "$1" != "run" ]] || { echo "==> Factory at work"; exit "${MOCK_RUN_RC:-0}"; }
EOF
chmod +x "${WORK_DIR}/bin/docker"

git init -q "${WORK_DIR}"
cd "${WORK_DIR}" || exit 1
echo '{"system_name": "canary", "os_image": "x", "fleet_secret": "CANARY"}' >system.json
echo "iso" >base.iso

# $1 the exit code of the factory, then the arguments of tool.sh.
run() {
  local rc="$1"
  shift
  rm -rf output
  HOME="${WORK_DIR}/home" PATH="${WORK_DIR}/bin:${PATH}" BUILD=1 DEBUG='' \
    MOCK_RUN_RC="${rc}" bash "${SRC_DIR}/../tool.sh" "$@" >terminal 2>&1
}
hits() { cat output/*.build.log terminal | grep -c CANARY || true; }
traced() { grep -q '^+' output/*.build.log && echo yes || echo no; }

for command in "image --platform x86_64" "installer --platform x86_64" "installer --base base.iso"; do
  # shellcheck disable=SC2086
  expect_rc "${command}: builds" "0" run 0 ${command} system.json
  expect "${command}: the factory gets the configuration" "CANARY" \
    bash -c 'jq -r .fleet_secret output/*.json'
  expect "${command}: the log is traced" "yes" traced
  expect "${command}: no secret in it" "0" hits
  # shellcheck disable=SC2086
  expect_rc "${command}: a failing factory" "1" run 1 ${command} system.json
  expect "${command}: no secret in what a failure shows" "0" hits
done
expect "the logins are their owner's" "1" \
  bash -c 'ls -l .docker/config.json | grep -c "^-rw-------"'
expect "the log and the configuration are their owner's" "2" \
  bash -c 'ls -l output/*.build.log output/*.json | grep -c "^-rw-------"'

summary
