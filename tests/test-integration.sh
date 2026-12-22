#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SETUP_SCRIPT="${REPO_ROOT}/setup-fedora-kde-rdp.sh"

# shellcheck source=tests/lib.sh
source "${SCRIPT_DIR}/lib.sh"
# shellcheck source=setup-fedora-kde-rdp.sh
source "${SETUP_SCRIPT}"

TARGET_CONTAINER=""
TARGET_USER="kdeuser"
TARGET_PASSWORD="${KDE_TEST_PASSWORD:-}"
KEEP_CONTAINER=false
RPM_CACHE_USED=false
PROVISION_EXTRA_ARGS=()

# Slow tests are opt-in (pass --all or individual --with-* flags)
WITH_REBOOT=false
WITH_RDP_VISUAL=false
WITH_DOCKER_RUN=false

# Test group opt-outs for faster targeted iteration
SKIP_KRDP=false
SKIP_SSH=false
SKIP_PROXIES=false
SKIP_DEV_TOOLS=false
SKIP_VSCODE=false
SKIP_DOCKER=false
SKIP_GPU=false
SKIP_LIMITS=false

while [[ $# -gt 0 ]]; do
  case "$1" in
    --container)
      TARGET_CONTAINER="$2"
      shift 2
      ;;
    --user)
      TARGET_USER="$2"
      shift 2
      ;;
    --password)
      TARGET_PASSWORD="$2"
      shift 2
      ;;
    --keep-container)
      KEEP_CONTAINER=true
      shift
      ;;
    --rpm-cache)
      RPM_CACHE_USED=true
      PROVISION_EXTRA_ARGS+=(--rpm-cache)
      shift
      ;;
    --rpm-cache-dir)
      RPM_CACHE_USED=true
      PROVISION_EXTRA_ARGS+=(--rpm-cache-dir "$2")
      shift 2
      ;;
    --with-reboot)
      WITH_REBOOT=true
      shift
      ;;
    --with-rdp-visual)
      WITH_RDP_VISUAL=true
      shift
      ;;
    --with-docker-run)
      WITH_DOCKER_RUN=true
      shift
      ;;
    --all)
      WITH_REBOOT=true
      WITH_RDP_VISUAL=true
      WITH_DOCKER_RUN=true
      shift
      ;;
    --skip-krdp)
      SKIP_KRDP=true
      shift
      ;;
    --skip-ssh)
      SKIP_SSH=true
      shift
      ;;
    --skip-proxies)
      SKIP_PROXIES=true
      shift
      ;;
    --skip-dev-tools)
      SKIP_DEV_TOOLS=true
      shift
      ;;
    --skip-vscode)
      SKIP_VSCODE=true
      shift
      ;;
    --skip-docker)
      SKIP_DOCKER=true
      shift
      ;;
    --skip-gpu)
      SKIP_GPU=true
      shift
      ;;
    --skip-limits)
      SKIP_LIMITS=true
      shift
      ;;
    --)
      shift
      PROVISION_EXTRA_ARGS+=("$@")
      break
      ;;
    *)
      printf 'Unknown integration test option: %s\n' "$1" >&2
      exit 2
      ;;
  esac
done

section "Integration Test Prerequisites"

if ! command -v incus >/dev/null 2>&1; then
  skip "Incus integration suite" "'incus' CLI is not installed on host"
  print_summary "Integration Tests"
  exit 0
fi

if ! incus info >/dev/null 2>&1; then
  skip "Incus integration suite" "cannot communicate with Incus daemon (service stopped or user not in incus-admin)"
  print_summary "Integration Tests"
  exit 0
fi

CREATED_EPHEMERAL=false
TMP_TEST_DIR="$(mktemp -d)"
TEST_SSH_KEY="${KDE_TEST_KEY:-${TMP_TEST_DIR}/id_ed25519}"
TEST_SSH_PUB="${TEST_SSH_KEY}.pub"
TEST_PASSWORD="${TARGET_PASSWORD:-TestPass-$(date +%s)}"
TEST_RDP_PROXY_PORT=""
TEST_SSH_PROXY_PORT=""

cleanup() {
  if [[ "$CREATED_EPHEMERAL" == true && "$KEEP_CONTAINER" != true && -n "$TARGET_CONTAINER" ]]; then
    incus delete -f "$TARGET_CONTAINER" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_TEST_DIR"
}
trap cleanup EXIT

pick_free_port() {
  local p
  for p in $(seq 34000 35000); do
    if ! ss -tln 2>/dev/null | grep -qE ":${p}[[:space:]]"; then
      printf '%s\n' "$p"
      return 0
    fi
  done
  return 1
}

if [[ -z "$TARGET_CONTAINER" ]]; then
  TARGET_CONTAINER="test-kde-rdp-$(python3 -c 'import secrets; print(secrets.token_hex(8))')"
  CREATED_EPHEMERAL=true

  if command -v ssh-keygen >/dev/null 2>&1; then
    ssh-keygen -t ed25519 -N "" -f "$TEST_SSH_KEY" -q
  else
    skip "ephemeral container SSH keygen" "'ssh-keygen' not installed on host"
  fi

  TEST_RDP_PROXY_PORT="$(pick_free_port || true)"
  TEST_SSH_PROXY_PORT="$(pick_free_port || true)"
  if [[ -n "$TEST_RDP_PROXY_PORT" && "$TEST_SSH_PROXY_PORT" == "$TEST_RDP_PROXY_PORT" ]]; then
    TEST_SSH_PROXY_PORT="$((TEST_RDP_PROXY_PORT + 1))"
  fi

  PROVISION_CMD=("$SETUP_SCRIPT" -n "$TARGET_CONTAINER" -u "$TARGET_USER")
  [[ -f "$TEST_SSH_PUB" ]] && PROVISION_CMD+=(-k "$TEST_SSH_PUB")
  [[ -n "$TEST_RDP_PROXY_PORT" ]] && PROVISION_CMD+=(--proxy-rdp-host-port "$TEST_RDP_PROXY_PORT" -l 127.0.0.1)
  [[ -n "$TEST_SSH_PROXY_PORT" ]] && PROVISION_CMD+=(--proxy-ssh-host-port "$TEST_SSH_PROXY_PORT")
  if [[ "$SKIP_LIMITS" != true ]]; then
    PROVISION_CMD+=(--cpu 2 --memory 4GiB --memlock 64MiB --storage 40GiB --egress-only)
  fi
  if [[ ${#PROVISION_EXTRA_ARGS[@]} -gt 0 ]]; then
    PROVISION_CMD+=("${PROVISION_EXTRA_ARGS[@]}")
  fi

  section "Provisioning Ephemeral Container (${TARGET_CONTAINER})"
  if USER_PASSWORD="$TEST_PASSWORD" "${PROVISION_CMD[@]}"; then
    pass "provision container '${TARGET_CONTAINER}'"
    assert_eq "manifest is private and owned by root" "0:600" \
      "$(incus exec "$TARGET_CONTAINER" -- stat -c %u:%a /etc/incus-kde.json)"
    if preview="$("$SETUP_SCRIPT" --update "$TARGET_CONTAINER" --check --diff 2>&1)"; then
      assert_contains "fresh managed files match Ansible" "$preview" "changed=0"
    else
      fail "preview Ansible update" "$preview"
    fi
    if [[ "$RPM_CACHE_USED" == true ]]; then
      assert_not_contains "rpm-cache device detached after provisioning" \
        "$(incus config device list "$TARGET_CONTAINER" 2>/dev/null || true)" "rpm-cache"
      assert_succeeds "temporary DNF5 keepcache drop-in removed after provisioning" \
        incus exec "$TARGET_CONTAINER" -- test ! -e /etc/dnf/libdnf5.conf.d/99-rpm-cache.conf
    fi
  else
    fail "provision container '${TARGET_CONTAINER}'" "setup script exited non-zero"
    print_summary "Integration Tests"
    exit 1
  fi
else
  if ! incus info "$TARGET_CONTAINER" >/dev/null 2>&1; then
    fail "locate existing container '${TARGET_CONTAINER}'" "container does not exist"
    print_summary "Integration Tests"
    exit 1
  fi
  pass "using existing container '${TARGET_CONTAINER}'"
fi

ct_exec() {
  incus exec "$TARGET_CONTAINER" -- "$@"
}

ct_user_exec() {
  local user_cmd="$1"
  incus exec "$TARGET_CONTAINER" -- su - "$TARGET_USER" -c "$user_cmd"
}

get_container_ip() {
  ct_exec bash -c "ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if (\$i==\"src\") {print \$(i+1); exit}}'" 2>/dev/null || true
}

# Managed desktops declare which optional features must work. Legacy guests
# without a manifest still use detection for read-only inspection.
features=""
if ct_exec test -e /etc/incus-kde.json; then
  if ! features="$(ct_exec cat /etc/incus-kde.json | PYTHONPATH="$REPO_ROOT/ansible/filter_plugins" python3 -c '
import json, sys
from desktop import FLAGS, validate
cfg = validate(json.load(sys.stdin))
print("managed", *(key for key in FLAGS if cfg[key]))')"; then
    fail "read valid desktop manifest" "cannot determine expected features"
    print_summary "Integration Tests"
    exit 1
  fi
fi

requested() {
  local flag="$1"
  shift
  if [[ -n "$features" ]]; then
    [[ " $features " == *" $flag "* ]]
  else
    "$@" >/dev/null 2>&1
  fi
}

# shellcheck source=tests/integration/desktop.sh
source "$SCRIPT_DIR/integration/desktop.sh"
# shellcheck source=tests/integration/ssh.sh
source "$SCRIPT_DIR/integration/ssh.sh"
# shellcheck source=tests/integration/network.sh
source "$SCRIPT_DIR/integration/network.sh"
# shellcheck source=tests/integration/applications.sh
source "$SCRIPT_DIR/integration/applications.sh"
# shellcheck source=tests/integration/docker.sh
source "$SCRIPT_DIR/integration/docker.sh"
# shellcheck source=tests/integration/gpu.sh
source "$SCRIPT_DIR/integration/gpu.sh"
# shellcheck source=tests/integration/visual.sh
source "$SCRIPT_DIR/integration/visual.sh"
# shellcheck source=tests/integration/reboot.sh
source "$SCRIPT_DIR/integration/reboot.sh"

print_summary "Integration Tests"
