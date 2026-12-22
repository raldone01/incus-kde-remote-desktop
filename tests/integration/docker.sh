#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 5. Isolated Docker
# ---------------------------------------------------------------------------
section "Isolated Docker"

if [[ "$SKIP_DOCKER" == true ]]; then
  skip "isolated Docker checks" "skipped by flag (--skip-docker)"
elif requested docker ct_exec rpm -q moby-engine; then
  assert_succeeds "docker.service is active inside container" \
    ct_exec systemctl is-active docker.service
  assert_succeeds "docker info works for user '${TARGET_USER}'" \
    ct_user_exec 'docker info >/dev/null'

  if [[ "$WITH_DOCKER_RUN" == true ]]; then
    assert_succeeds "docker run --rm hello-world succeeds" \
      ct_user_exec 'docker run --rm hello-world >/dev/null'
  else
    skip "docker run --rm hello-world" "slow network test (pass --with-docker-run or --all to enable)"
  fi
else
  skip "isolated Docker checks" "Docker not installed in container (--no-docker)"
fi
