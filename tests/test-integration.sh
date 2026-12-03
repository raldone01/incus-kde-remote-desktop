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
KEEP_CONTAINER=false
PROVISION_EXTRA_ARGS=()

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
    --keep-container)
      KEEP_CONTAINER=true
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
TEST_SSH_KEY="${TMP_TEST_DIR}/id_ed25519"
TEST_SSH_PUB="${TEST_SSH_KEY}.pub"
TEST_PASSWORD="TestPass-$(date +%s)"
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
  TARGET_CONTAINER="test-kde-rdp-$$"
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

  PROVISION_CMD=("$SETUP_SCRIPT" -n "$TARGET_CONTAINER" -u "$TARGET_USER" --recreate)
  [[ -f "$TEST_SSH_PUB" ]] && PROVISION_CMD+=(-k "$TEST_SSH_PUB")
  [[ -n "$TEST_RDP_PROXY_PORT" ]] && PROVISION_CMD+=(--proxy-rdp-host-port "$TEST_RDP_PROXY_PORT" -l 127.0.0.1)
  [[ -n "$TEST_SSH_PROXY_PORT" ]] && PROVISION_CMD+=(--proxy-ssh-host-port "$TEST_SSH_PROXY_PORT")
  if ! host_has_nvidia_gpu; then
    PROVISION_CMD+=(--no-cuda)
  fi
  if [[ ${#PROVISION_EXTRA_ARGS[@]} -gt 0 ]]; then
    PROVISION_CMD+=("${PROVISION_EXTRA_ARGS[@]}")
  fi

  section "Provisioning Ephemeral Container (${TARGET_CONTAINER})"
  if USER_PASSWORD="$TEST_PASSWORD" "${PROVISION_CMD[@]}"; then
    pass "provision container '${TARGET_CONTAINER}'"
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
  local cmd="$1"
  incus exec "$TARGET_CONTAINER" -- su - "$TARGET_USER" -c "$cmd"
}

section "Core Services: Plasma Wayland & KRdp (PAM Auth)"

assert_succeeds "plasma-headless-session.service is active" \
  ct_exec systemctl --user -M "${TARGET_USER}@" is-active plasma-headless-session.service

assert_succeeds "app-org.kde.krdpserver.service is active" \
  ct_exec systemctl --user -M "${TARGET_USER}@" is-active app-org.kde.krdpserver.service

assert_succeeds "KRdp is listening on container port 3389" \
  ct_exec bash -c "ss -tln | grep -q ':3389 '"

KRDP_CMDLINE="$(ct_exec bash -c 'tr "\0" " " < /proc/$(pgrep -x krdpserver | head -n 1)/cmdline' 2>/dev/null || true)"
assert_not_contains "krdpserver cmdline has no --password" "$KRDP_CMDLINE" "--password"
assert_not_contains "krdpserver cmdline has no --username" "$KRDP_CMDLINE" "--username"

KRDP_RC="$(ct_exec cat "/home/${TARGET_USER}/.config/krdpserverrc" 2>/dev/null || true)"
assert_contains "krdpserverrc enables SystemUserEnabled=true" "$KRDP_RC" "SystemUserEnabled=true"

assert_succeeds "no plaintext password.txt exists" \
  ct_exec test ! -e "/home/${TARGET_USER}/.config/krdp/password.txt"

PERM_OUT="$(ct_user_exec 'XDG_RUNTIME_DIR=/run/user/$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus busctl --user call org.freedesktop.impl.portal.PermissionStore /org/freedesktop/impl/portal/PermissionStore org.freedesktop.impl.portal.PermissionStore Lookup ss kde-authorized remote-desktop' 2>/dev/null || true)"
assert_contains "org.kde.krdpserver pre-authorized in portal PermissionStore" "$PERM_OUT" "org.kde.krdpserver"

section "Hardened OpenSSH Server (sshd)"

assert_succeeds "sshd.service is enabled on boot" \
  ct_exec systemctl is-enabled sshd.service

assert_succeeds "sshd.service is active" \
  ct_exec systemctl is-active sshd.service

assert_succeeds "sshd is listening on container port 22" \
  ct_exec bash -c "ss -tln | grep -q ':22 '"

SSHD_T="$(ct_exec sshd -T 2>/dev/null || true)"
assert_contains "sshd effective config: port 22" "$SSHD_T" "port 22"
assert_contains "sshd effective config: permitrootlogin no" "$SSHD_T" "permitrootlogin no"
assert_contains "sshd effective config: passwordauthentication no" "$SSHD_T" "passwordauthentication no"
assert_contains "sshd effective config: kbdinteractiveauthentication no" "$SSHD_T" "kbdinteractiveauthentication no"
assert_contains "sshd effective config: pubkeyauthentication yes" "$SSHD_T" "pubkeyauthentication yes"
assert_contains "sshd effective config: authenticationmethods publickey" "$SSHD_T" "authenticationmethods publickey"

if [[ -f "$TEST_SSH_KEY" ]] && command -v ssh >/dev/null 2>&1; then
  CONTAINER_IP="$(ct_exec bash -c "ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if (\$i==\"src\") {print \$(i+1); exit}}'" 2>/dev/null || true)"
  if [[ -n "$CONTAINER_IP" ]]; then
    assert_eq "SSH login succeeds with authorized key" "$TARGET_USER" \
      "$(ssh -i "$TEST_SSH_KEY" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "${TARGET_USER}@${CONTAINER_IP}" whoami 2>/dev/null || true)"
    assert_fails "SSH login rejected for root" \
      ssh -i "$TEST_SSH_KEY" -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "root@${CONTAINER_IP}" whoami
    assert_fails "SSH login rejected without key (password auth disabled)" \
      ssh -o BatchMode=yes -o PubkeyAuthentication=no -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "${TARGET_USER}@${CONTAINER_IP}" whoami
  else
    skip "live SSH client tests" "could not determine container IPv4 address"
  fi
else
  skip "live SSH client tests" "requires ephemeral test key and host 'ssh' client"
fi

section "Optional Host Proxy Devices"

DEV_LIST="$(incus config device list "$TARGET_CONTAINER" 2>/dev/null || true)"
if grep -qx "rdp" <<< "$DEV_LIST"; then
  pass "Incus 'rdp' host proxy device attached"
else
  skip "Incus 'rdp' host proxy device" "container was not provisioned with --proxy-rdp-host-port"
fi

if grep -qx "ssh" <<< "$DEV_LIST"; then
  pass "Incus 'ssh' host proxy device attached"
else
  skip "Incus 'ssh' host proxy device" "container was not provisioned with --proxy-ssh-host-port"
fi

section "Boot Persistence (Container Restart)"

if incus restart "$TARGET_CONTAINER" >/dev/null 2>&1; then
  SSH_UP=false
  RDP_UP=false
  for _ in $(seq 1 30); do
    [[ "$SSH_UP" != true ]] && ct_exec bash -c "ss -tln | grep -q ':22 '" >/dev/null 2>&1 && SSH_UP=true
    [[ "$RDP_UP" != true ]] && ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1 && RDP_UP=true
    [[ "$SSH_UP" == true && "$RDP_UP" == true ]] && break
    sleep 1
  done
  assert_eq "sshd listens on :22 after reboot" "true" "$SSH_UP"
  assert_eq "krdpserver listens on :3389 after reboot" "true" "$RDP_UP"
else
  fail "restart container for boot persistence check" "incus restart failed"
fi

section "Dev Tools, ssh-agent & VS Code"

if ct_exec rpm -q git fastfetch rust cargo >/dev/null 2>&1; then
  assert_succeeds "git, fastfetch, rustc, cargo, gcc, cmake, ninja, meson installed" \
    ct_user_exec 'command -v git fastfetch rustc cargo clippy-driver rustfmt gcc g++ clang make cmake ninja meson >/dev/null'
  assert_succeeds "ssh-agent.socket is active" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-active ssh-agent.socket
  assert_succeeds "SSH_AUTH_SOCK is exported in login shell" \
    ct_user_exec '[[ -n "${SSH_AUTH_SOCK:-}" && -S "${SSH_AUTH_SOCK}" ]]'
else
  skip "dev tools & ssh-agent checks" "dev tools not installed in container (--no-dev-tools)"
fi

if ct_exec rpm -q code >/dev/null 2>&1; then
  assert_succeeds "VS Code (code --version) works" \
    ct_user_exec 'code --version >/dev/null'
else
  skip "VS Code check" "VS Code not installed in container (--no-vscode)"
fi

section "Isolated Docker"

if ct_exec rpm -q moby-engine >/dev/null 2>&1; then
  assert_succeeds "docker.service is active inside container" \
    ct_exec systemctl is-active docker.service
  assert_succeeds "docker info works for user '${TARGET_USER}'" \
    ct_user_exec 'docker info >/dev/null'
else
  skip "isolated Docker checks" "Docker not installed in container (--no-docker)"
fi

section "GPU, Vulkan, VA-API & NVIDIA/CUDA (Host-Hardware Gated)"

if [[ -d /dev/dri ]] && compgen -G "/dev/dri/renderD*" >/dev/null; then
  if command -v vulkaninfo >/dev/null 2>&1 && vulkaninfo --summary 2>/dev/null | grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU'; then
    VULKAN_OUT="$(ct_user_exec 'vulkaninfo --summary' 2>/dev/null || true)"
    if grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU' <<< "$VULKAN_OUT"; then
      pass "hardware Vulkan GPU visible inside container"
    else
      fail "hardware Vulkan GPU visible inside container" "no non-CPU Vulkan device reported by vulkaninfo"
    fi
  else
    skip "Vulkan GPU passthrough check" "no hardware Vulkan GPU detected via vulkaninfo on host"
  fi
else
  skip "Vulkan GPU passthrough check" "no DRM render nodes (/dev/dri/renderD*) on host"
fi

# Check VA-API capability on host
ATTACHED_ALL_GPUS=true
VAAPI_SPEC="auto"
resolve_vaapi_support
if [[ "$VAAPI_ENABLED" == true ]]; then
  if ct_exec command -v vainfo >/dev/null 2>&1; then
    assert_succeeds "vainfo succeeds inside container (${VAAPI_SUMMARY})" \
      ct_user_exec 'vainfo --display drm --device /dev/dri/renderD128 >/dev/null'
  else
    skip "VA-API check" "libva-utils/vainfo not installed in container (--no-vaapi)"
  fi
else
  skip "VA-API check" "no VA-API capable GPU detected on host"
fi

if host_has_nvidia_gpu; then
  if ! command -v nvidia-container-cli >/dev/null 2>&1; then
    skip "NVIDIA GPU & CUDA checks" "nvidia-container-cli not installed on host"
  else
    assert_succeeds "nvidia-smi works inside container" ct_user_exec 'nvidia-smi >/dev/null'
    assert_succeeds "nvidia-drm_gbm.so symlink exists" ct_exec test -L /usr/lib64/gbm/nvidia-drm_gbm.so
    if ct_exec test -x /usr/local/cuda/bin/nvcc; then
      assert_succeeds "CUDA nvcc --version works" ct_user_exec 'nvcc --version >/dev/null'
    else
      skip "CUDA nvcc check" "CUDA toolkit not installed in container (--no-cuda)"
    fi
  fi
else
  skip "NVIDIA GPU & CUDA checks" "no NVIDIA GPU detected on host"
fi

print_summary "Integration Tests"
