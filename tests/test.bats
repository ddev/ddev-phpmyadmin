#!/usr/bin/env bats

# Bats is a testing framework for Bash
# Documentation https://bats-core.readthedocs.io/en/stable/
# Bats libraries documentation https://github.com/ztombol/bats-docs

# For local tests, install bats-core, bats-assert, bats-file, bats-support
# And run this in the add-on root directory:
#   bats ./tests/test.bats
# To exclude release tests:
#   bats ./tests/test.bats --filter-tags '!release'
# For debugging:
#   bats ./tests/test.bats --show-output-of-passing-tests --verbose-run --print-output-on-failure

setup() {
  set -eu -o pipefail

  # Override this variable for your add-on:
  export GITHUB_REPO=ddev/ddev-phpmyadmin

  TEST_BREW_PREFIX="$(brew --prefix 2>/dev/null || true)"
  export BATS_LIB_PATH="${BATS_LIB_PATH}:${TEST_BREW_PREFIX}/lib:/usr/lib/bats"
  bats_load_library bats-assert
  bats_load_library bats-file
  bats_load_library bats-support

  export DIR="$(cd "$(dirname "${BATS_TEST_FILENAME}")/.." >/dev/null 2>&1 && pwd)"
  export PROJNAME="test-$(basename "${GITHUB_REPO}")"
  mkdir -p ~/tmp
  export TESTDIR=$(mktemp -d ~/tmp/${PROJNAME}.XXXXXX)
  export DDEV_NONINTERACTIVE=true
  export DDEV_NO_INSTRUMENTATION=true
  export CI=true
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1 || true
  cd "${TESTDIR}"
  run ddev config --project-name="${PROJNAME}" --project-tld=ddev.site
  assert_success
  run ddev start -y
  assert_success
}

health_checks() {
  # Make sure we can hit the 8037 port successfully
  run curl -sfI https://${PROJNAME}.ddev.site:8037
  assert_success
  assert_output --partial "HTTP/2 200"
  assert_output --partial "server: Apache"
  assert_output --partial "x-powered-by: PHP"

  run curl -sf https://${PROJNAME}.ddev.site:8037
  assert_success
  assert_output --partial "phpMyAdmin"

  # Make sure `ddev phpmyadmin` works
  DDEV_DEBUG=true run ddev phpmyadmin
  assert_success
  assert_output --partial "FULLURL https://${PROJNAME}.ddev.site:8037"
}

host_user_checks() {
  # The container itself runs as the host user, not only Apache
  run docker inspect --format '{{.Config.User}}' "ddev-${PROJNAME}-phpmyadmin"
  assert_success
  assert_output "$(id -u):$(id -g)"

  # Every Apache process runs as the host user
  run docker exec "ddev-${PROJNAME}-phpmyadmin" bash -c 'for pid in $(grep -lx apache2 /proc/[0-9]*/comm); do stat -c %u:%g "${pid%/comm}"; done | sort -u'
  assert_success
  assert_output "$(id -u):$(id -g)"

  # The image's entrypoint could still write its config
  run docker exec "ddev-${PROJNAME}-phpmyadmin" test -s /etc/phpmyadmin/config.secret.inc.php
  assert_success

  # Apache can write its access log
  run ddev logs -s phpmyadmin
  assert_success
  assert_output --partial "GET / HTTP/1.1"
  refute_output --partial "Permission denied"
  refute_output --partial "not permitted"
}

teardown() {
  set -eu -o pipefail
  ddev delete -Oy "${PROJNAME}" >/dev/null 2>&1
  # Persist TESTDIR if running inside GitHub Actions. Useful for uploading test result artifacts
  # See example at https://github.com/ddev/github-action-add-on-test#preserving-artifacts
  if [ -n "${GITHUB_ENV:-}" ]; then
    [ -e "${GITHUB_ENV:-}" ] && echo "TESTDIR=${HOME}/tmp/${PROJNAME}" >> "${GITHUB_ENV}"
  else
    [ "${TESTDIR}" != "" ] && rm -rf "${TESTDIR}"
  fi
}

@test "install from directory" {
  set -eu -o pipefail

  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success

  run ddev restart -y
  assert_success

  health_checks
  host_user_checks
}

@test "without the router, port 8036 listens on localhost unless bind_all_interfaces is set" {
  set -eu -o pipefail

  # Use a separate global config, to keep the user's own as it is
  export DDEV_XDG_CONFIG_HOME="${TESTDIR}/global"
  run ddev config global --omit-containers=ddev-router
  assert_success

  run ddev add-on get "${DIR}"
  assert_success
  assert_file_contains .ddev/docker-compose.phpmyadmin_norouter.yaml " 127.0.0.1:8036:8080"

  run ddev config --bind-all-interfaces
  assert_success
  run ddev add-on get "${DIR}"
  assert_success
  assert_file_contains .ddev/docker-compose.phpmyadmin_norouter.yaml " 0.0.0.0:8036:8080"
}

# bats test_tags=release
@test "install from release" {
  set -eu -o pipefail

  echo "# ddev add-on get ${GITHUB_REPO} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${GITHUB_REPO}"
  assert_success

  run ddev restart -y
  assert_success

  health_checks
}

@test "install from directory with nonstandard port and .env.phpmyadmin" {
  set -eu -o pipefail

  run ddev config --router-http-port=8080 --router-https-port=8443
  assert_success

  run ddev dotenv set .ddev/.env.phpmyadmin --phpmyadmin-docker-image=phpmyadmin:5.2.2
  assert_success
  assert_file_exist .ddev/.env.phpmyadmin

  echo "# ddev add-on get ${DIR} with project ${PROJNAME} in $(pwd)" >&3
  run ddev add-on get "${DIR}"
  assert_success

  run ddev restart -y
  assert_success

  health_checks
  host_user_checks
}
