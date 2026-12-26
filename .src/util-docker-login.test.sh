#!/bin/bash
# SPDX-License-Identifier: Apache-2.0

# The logins tool.sh pulls with: the developer's, and over them the ones of the
# configuration.

SRC_DIR="$( cd -- "$( dirname -- "${BASH_SOURCE[0]}" )" &> /dev/null && pwd )"
# shellcheck source=lib-test.sh
source "${SRC_DIR}/lib-test.sh"

WORK_DIR="$(mktemp -d)"
# shellcheck disable=SC2064
trap "rm -rf '${WORK_DIR}'" EXIT
export DOCKER_CONFIG="${WORK_DIR}/docker"
export CONFIG_PATH="${WORK_DIR}/system.json"
mkdir -p "${DOCKER_CONFIG}"

login() { bash "${SRC_DIR}/util-docker-login.sh" >"${WORK_DIR}/out" 2>&1; }
# $1 the server. Its login as user:password.
login_of() {
  jq -r --arg s "$1" '.auths[$s].auth | @base64d' "${DOCKER_CONFIG}/config.json"
}

jq -n '{auths: {"r.example": {auth: ("dev:own" | @base64)},
  "other.example": {auth: ("dev:other" | @base64)}}}' >"${DOCKER_CONFIG}/config.json"
chmod 644 "${DOCKER_CONFIG}/config.json"
echo '{"update_registry": "r.example/x", "update_registry_user": "u", "update_registry_password": "p",
  "docker_registries": [{"server": "docker.io", "user": "hub", "password": "h"}]}' >"${CONFIG_PATH}"

expect_rc "logs in" 0 login
expect "the configuration wins for the same server" "u:p" login_of "r.example"
expect "the developer's other logins stay" "dev:other" login_of "other.example"
expect "Docker Hub under the name docker looks for" "hub:h" login_of "https://index.docker.io/v1/"
expect "the file is its owner's alone" "-rw-------" \
  bash -c 'ls -l "$1" | cut -c1-10' _ "${DOCKER_CONFIG}/config.json"

echo '{"update_registry": "r.example"}' >"${CONFIG_PATH}"
expect_rc "no credentials in the configuration" 0 login
expect "leaves what is there" "u:p" login_of "r.example"

summary
