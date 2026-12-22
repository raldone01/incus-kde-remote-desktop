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
TARGET_PASSWORD=""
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
TEST_SSH_KEY="${TMP_TEST_DIR}/id_ed25519"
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
    if preview="$("$SETUP_SCRIPT" --update "$TARGET_CONTAINER" --check --tags krdp,ssh,policy 2>&1)"; then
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

# ---------------------------------------------------------------------------
# 1. Core Services: Plasma Wayland & KRdp (PAM Auth)
# ---------------------------------------------------------------------------
section "Core Services: Plasma Wayland & KRdp (PAM Auth)"

if [[ "$SKIP_KRDP" == true ]]; then
  skip "Plasma & KRdp checks" "skipped by flag (--skip-krdp)"
else
  assert_succeeds "plasma-headless-session.service is active" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-active plasma-headless-session.service

  assert_succeeds "app-org.kde.krdpserver.service is active" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-active app-org.kde.krdpserver.service

  assert_succeeds "KRdp is listening on container port 3389" \
    ct_exec bash -c "ss -tln | grep -q ':3389 '"

  # shellcheck disable=SC2016
  KRDP_CMDLINE="$(ct_exec bash -c 'tr "\0" " " < /proc/$(pgrep -x krdpserver | head -n 1)/cmdline' 2>/dev/null || true)"
  assert_not_contains "krdpserver cmdline has no --password" "$KRDP_CMDLINE" "--password"
  assert_not_contains "krdpserver cmdline has no --username" "$KRDP_CMDLINE" "--username"

  KRDP_RC="$(ct_exec cat "/home/${TARGET_USER}/.config/krdpserverrc" 2>/dev/null || true)"
  assert_contains "krdpserverrc enables SystemUserEnabled=true" "$KRDP_RC" "SystemUserEnabled=true"

  assert_succeeds "no plaintext password.txt exists" \
    ct_exec test ! -e "/home/${TARGET_USER}/.config/krdp/password.txt"

  # shellcheck disable=SC2016
  PERM_OUT="$(ct_user_exec 'XDG_RUNTIME_DIR=/run/user/$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus busctl --user call org.freedesktop.impl.portal.PermissionStore /org/freedesktop/impl/portal/PermissionStore org.freedesktop.impl.portal.PermissionStore Lookup ss kde-authorized remote-desktop' 2>/dev/null || true)"
  assert_contains "org.kde.krdpserver pre-authorized in portal PermissionStore" "$PERM_OUT" "org.kde.krdpserver"

  assert_succeeds "kwinoutputconfig.json exists for user" \
    ct_exec test -f "/home/${TARGET_USER}/.config/kwinoutputconfig.json"

  assert_succeeds "polkit power rule exists for container user reboot/poweroff" \
    ct_exec test -f /etc/polkit-1/rules.d/50-container-power.rules

  assert_eq "logind CanReboot returns yes for container user" 's "yes"' \
    "$(ct_user_exec 'busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanReboot' 2>/dev/null | tr -d '\r' || true)"

  assert_eq "logind CanPowerOff returns yes for container user" 's "yes"' \
    "$(ct_user_exec 'busctl call org.freedesktop.login1 /org/freedesktop/login1 org.freedesktop.login1.Manager CanPowerOff' 2>/dev/null | tr -d '\r' || true)"

  assert_contains "plasma-headless-session.service sets Restart=always for logout recovery" \
    "$(ct_exec cat "/home/${TARGET_USER}/.config/systemd/user/plasma-headless-session.service" 2>/dev/null || true)" \
    "Restart=always"

  assert_succeeds "KWallet and full KDE Plasma desktop components are installed" \
    ct_exec rpm -q kf6-kwallet kwalletmanager5 pam-kwallet kio-extras kio-fuse konsole-part ark spectacle gwenview okular kcalc plasma-systemmonitor kinfocenter plasma-workspace-wallpapers kdeplasma-addons xdg-desktop-portal-gtk

  assert_succeeds "kwalletd6 and ksecretd binaries are available" \
    ct_exec bash -c 'command -v kwalletd6 >/dev/null && command -v ksecretd >/dev/null'

  KWALLET_RC="$(ct_exec cat "/home/${TARGET_USER}/.config/kwalletrc" 2>/dev/null || true)"
  assert_not_contains "KWallet is not disabled in kwalletrc" "$KWALLET_RC" "Enabled=false"
  assert_contains "kwalletrc sets First Use=false" "$KWALLET_RC" "First Use=false"
  assert_contains "kwalletrc sets Enabled=true" "$KWALLET_RC" "Enabled=true"
  assert_contains "kwalletrc sets Default Wallet=kdewallet" "$KWALLET_RC" "Default Wallet=kdewallet"
  assert_eq "kdewallet.salt is 56 bytes" "56" \
    "$(ct_exec stat -c %s "/home/${TARGET_USER}/.local/share/kwalletd/kdewallet.salt" 2>/dev/null || echo 0)"
  assert_succeeds "kdewallet.kwl exists and is non-empty" \
    ct_exec test -s "/home/${TARGET_USER}/.local/share/kwalletd/kdewallet.kwl"

  # shellcheck disable=SC2016
  KSCREEN_OUT="$(ct_user_exec '
    export XDG_RUNTIME_DIR=/run/user/$(id -u)
    export DBUS_SESSION_BUS_ADDRESS=unix:path=${XDG_RUNTIME_DIR}/bus
    WAYLAND_DISP=$(systemctl --user show-environment 2>/dev/null | sed -n "s/^WAYLAND_DISPLAY=//p" | head -n 1)
    if [[ -z "$WAYLAND_DISP" ]]; then
      for s in "${XDG_RUNTIME_DIR}"/wayland-*; do
        [[ -S "$s" ]] && { WAYLAND_DISP=$(basename "$s"); break; }
      done
    fi
    WAYLAND_DISPLAY="${WAYLAND_DISP:-wayland-0}" QT_QPA_PLATFORM=wayland kscreen-doctor -j
  ' 2>/dev/null || true)"
  assert_contains "kscreen-doctor reports active Virtual-0 output" "$KSCREEN_OUT" '"name": "Virtual-0"'

  # Verify KDE inside the container accepts integer and fractional scales via
  # render_kwin_output_config() in isolated kwin_wayland --virtual sessions
  # (completely independent of host KDE availability).
  TARGET_UID="$(ct_exec id -u "$TARGET_USER" 2>/dev/null || true)"
  TARGET_GID="$(ct_exec id -g "$TARGET_USER" 2>/dev/null || true)"
  for test_scale in 1 1.25 1.5 1.75 2; do
    KWIN_CFG_JSON="$(render_kwin_output_config 3840 2160 "$test_scale")"
    KWIN_CT_CHECK="$(
      incus exec "$TARGET_CONTAINER" \
        --user "$TARGET_UID" --group "$TARGET_GID" \
        --env "HOME=/home/${TARGET_USER}" \
        --env "TEST_SCALE=${test_scale}" \
        --env "KWIN_CFG_JSON=${KWIN_CFG_JSON}" \
        -- bash -s <<'CT_KWIN_EOF'
set -euo pipefail
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT
mkdir -p "${TMP_DIR}/runtime" "${TMP_DIR}/config"
chmod 700 "${TMP_DIR}/runtime"
printf '%s\n' "$KWIN_CFG_JSON" >"${TMP_DIR}/config/kwinoutputconfig.json"
SOCK="test-kwin-scale-$$-${TEST_SCALE//./_}"
cat <<EOF >"${TMP_DIR}/probe.sh"
#!/usr/bin/env bash
for _ in \$(seq 1 40); do
  if WAYLAND_DISPLAY='${SOCK}' QT_QPA_PLATFORM=wayland kscreen-doctor -j >'${TMP_DIR}/kscreen.json' 2>/dev/null && grep -q '"outputs"' '${TMP_DIR}/kscreen.json'; then
    exit 0
  fi
  sleep 0.1
done
exit 1
EOF
chmod +x "${TMP_DIR}/probe.sh"
env -u WAYLAND_DISPLAY -u DISPLAY -u QT_QPA_PLATFORM -u DBUS_SESSION_BUS_ADDRESS \
  XDG_RUNTIME_DIR="${TMP_DIR}/runtime" \
  XDG_CONFIG_HOME="${TMP_DIR}/config" \
  timeout 25 kwin_wayland \
  --virtual --width 3840 --height 2160 \
  --socket "${SOCK}" --no-lockscreen \
  --exit-with-session "${TMP_DIR}/probe.sh" >/dev/null 2>&1 || true

if [[ ! -s "${TMP_DIR}/kscreen.json" ]]; then
  echo "NO_OUTPUT"
  exit 0
fi

python3 - "${TMP_DIR}/kscreen.json" "${TEST_SCALE}" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
expected_scale = float(sys.argv[2])
out = data["outputs"][0]
actual_scale = float(out["scale"])
mode_size = out["modes"][0]["size"]
logical = data["screen"]["currentSize"]
exp_w = round(3840 / expected_scale)
exp_h = round(2160 / expected_scale)
ok = (
    mode_size["width"] == 3840
    and mode_size["height"] == 2160
    and abs(actual_scale - expected_scale) < 1e-4
    and abs(logical["width"] - exp_w) <= 1
    and abs(logical["height"] - exp_h) <= 1
)
status = "OK" if ok else "MISMATCH"
print(f"{status}|mode={mode_size['width']}x{mode_size['height']}|scale={actual_scale}|logical={logical['width']}x{logical['height']}|expected_logical={exp_w}x{exp_h}")
PYEOF
CT_KWIN_EOF
    )"
    if [[ "$KWIN_CT_CHECK" == OK\|* ]]; then
      pass "container KDE kwin_wayland accepts scale ${test_scale} (${KWIN_CT_CHECK#OK|})"
    else
      fail "container KDE kwin_wayland accepts scale ${test_scale}" "${KWIN_CT_CHECK:-kscreen-doctor -j did not produce output}"
    fi
  done

  if ct_exec bash -c 'command -v flatpak >/dev/null 2>&1'; then
    FLATPAK_REMOTES="$(ct_exec flatpak remotes --columns=name 2>/dev/null || true)"
    assert_contains "Flathub Flatpak remote configured" "$FLATPAK_REMOTES" "flathub"
    assert_succeeds "polkit software rule file exists for Flatpak/Discover" \
      ct_exec test -f /etc/polkit-1/rules.d/50-container-software.rules
    # shellcheck disable=SC2016
    assert_succeeds "polkit authorizes Flatpak app-install for ${TARGET_USER}" \
      ct_user_exec 'pkcheck --action-id org.freedesktop.Flatpak.app-install --process "$$"'
    # shellcheck disable=SC2016
    assert_succeeds "polkit authorizes Flatpak runtime-install for ${TARGET_USER}" \
      ct_user_exec 'pkcheck --action-id org.freedesktop.Flatpak.runtime-install --process "$$"'
    # shellcheck disable=SC2016
    assert_succeeds "polkit authorizes PackageKit package-install for ${TARGET_USER}" \
      ct_user_exec 'pkcheck --action-id org.freedesktop.packagekit.package-install --process "$$"'
  else
    skip "Flathub Flatpak remote check" "'flatpak' is not installed inside container"
  fi

  assert_fails "NetworkManager.service is not active (systemd-networkd manages eth0)" \
    ct_exec systemctl is-active NetworkManager.service

  PK_NET_STATE="$(ct_exec busctl get-property org.freedesktop.PackageKit /org/freedesktop/PackageKit org.freedesktop.PackageKit NetworkState 2>/dev/null | awk '{print $2}' || true)"
  if [[ "$PK_NET_STATE" =~ ^[0-9]+$ && "$PK_NET_STATE" -ge 2 ]]; then
    pass "PackageKit reports online NetworkState (${PK_NET_STATE}; not offline/cacheonly)"
  else
    fail "PackageKit reports online NetworkState" "observed NetworkState='${PK_NET_STATE:-empty}' (1=offline)"
  fi
fi

# ---------------------------------------------------------------------------
# 1b. Host Timezone Configuration
# ---------------------------------------------------------------------------
section "Host Timezone Configuration"

EXPECTED_HOST_TIMEZONE=true
if [[ ${#PROVISION_EXTRA_ARGS[@]} -gt 0 ]]; then
  for _tz_arg in "${PROVISION_EXTRA_ARGS[@]}"; do
    case "$_tz_arg" in
      --host-timezone) EXPECTED_HOST_TIMEZONE=true ;;
      --no-host-timezone) EXPECTED_HOST_TIMEZONE=false ;;
    esac
  done
fi

HOST_TZ_DETECTED="$(detect_host_timezone 2>/dev/null || true)"
CT_LOCALTIME_TARGET="$(ct_exec readlink -f /etc/localtime 2>/dev/null || true)"
CT_TIMEDATECTL_TZ="$(ct_exec timedatectl show -p Timezone --value 2>/dev/null | tr -d '\r' || true)"
CT_USER_TZ_OFFSET="$(ct_user_exec 'date +%z' 2>/dev/null | tr -d '\r' || true)"
CT_USER_TZ_ABBR="$(ct_user_exec 'date +%Z' 2>/dev/null | tr -d '\r' || true)"

if [[ "$CREATED_EPHEMERAL" == true && "$EXPECTED_HOST_TIMEZONE" == false ]]; then
  assert_eq "container keeps default UTC timezone abbreviation with --no-host-timezone" "UTC" "$CT_USER_TZ_ABBR"
  assert_eq "container keeps default +0000 UTC offset with --no-host-timezone" "+0000" "$CT_USER_TZ_OFFSET"
  if [[ -n "$CT_TIMEDATECTL_TZ" ]]; then
    if [[ "$CT_TIMEDATECTL_TZ" == "UTC" || "$CT_TIMEDATECTL_TZ" == "Etc/UTC" ]]; then
      pass "timedatectl reports default UTC timezone (${CT_TIMEDATECTL_TZ}) with --no-host-timezone"
    else
      fail "timedatectl reports default UTC timezone with --no-host-timezone" "got '${CT_TIMEDATECTL_TZ}'"
    fi
  else
    pass "container keeps default unset/UTC timedatectl timezone with --no-host-timezone"
  fi
  if [[ -n "$HOST_TZ_DETECTED" && "$HOST_TZ_DETECTED" != "UTC" && "$HOST_TZ_DETECTED" != "Etc/UTC" ]]; then
    if [[ "$CT_TIMEDATECTL_TZ" != "$HOST_TZ_DETECTED" ]]; then
      pass "container did not inherit non-UTC host timezone '${HOST_TZ_DETECTED}' with --no-host-timezone"
    else
      fail "container did not inherit non-UTC host timezone with --no-host-timezone" "got '${CT_TIMEDATECTL_TZ}'"
    fi
  fi
elif [[ -z "$HOST_TZ_DETECTED" ]]; then
  skip "host timezone sync check" "host timezone could not be detected on this host"
elif [[ "$CREATED_EPHEMERAL" != true && ("$CT_TIMEDATECTL_TZ" == "UTC" || "$CT_TIMEDATECTL_TZ" == "Etc/UTC" || -z "$CT_TIMEDATECTL_TZ") && "$HOST_TZ_DETECTED" != "UTC" && "$HOST_TZ_DETECTED" != "Etc/UTC" ]]; then
  skip "host timezone sync check" "existing container uses UTC (possibly provisioned with --no-host-timezone)"
else
  assert_succeeds "/etc/localtime is a symlink inside container" \
    ct_exec test -L /etc/localtime
  assert_eq "/etc/localtime resolves to host zoneinfo (${HOST_TZ_DETECTED})" \
    "/usr/share/zoneinfo/${HOST_TZ_DETECTED}" "$CT_LOCALTIME_TARGET"
  assert_eq "timedatectl reports host timezone (${HOST_TZ_DETECTED})" \
    "$HOST_TZ_DETECTED" "$CT_TIMEDATECTL_TZ"
  assert_eq "container user login shell UTC offset matches host" \
    "$(date +%z)" "$CT_USER_TZ_OFFSET"
fi

# ---------------------------------------------------------------------------
# 2. Hardened OpenSSH Server (sshd)
# ---------------------------------------------------------------------------
section "Hardened OpenSSH Server (sshd)"

if [[ "$SKIP_SSH" == true ]]; then
  skip "OpenSSH server checks" "skipped by flag (--skip-ssh)"
else
  assert_succeeds "sshd.service is enabled on boot" \
    ct_exec systemctl is-enabled sshd.service

  assert_succeeds "sshd.service is active" \
    ct_exec systemctl is-active sshd.service

  assert_succeeds "sshd is listening on container port 22" \
    ct_exec bash -c "ss -tln | grep -q ':22 '"

  SSHD_T="$(ct_exec sshd -T 2>/dev/null || true)"
  SSHD_T="${SSHD_T,,}"
  assert_contains "sshd effective config: port 22" "$SSHD_T" "port 22"
  assert_contains "sshd effective config: permitrootlogin no" "$SSHD_T" "permitrootlogin no"
  assert_contains "sshd effective config: passwordauthentication no" "$SSHD_T" "passwordauthentication no"
  assert_contains "sshd effective config: kbdinteractiveauthentication no" "$SSHD_T" "kbdinteractiveauthentication no"
  assert_contains "sshd effective config: pubkeyauthentication yes" "$SSHD_T" "pubkeyauthentication yes"
  assert_contains "sshd effective config: authenticationmethods publickey" "$SSHD_T" "authenticationmethods publickey"

  if [[ -f "$TEST_SSH_KEY" ]] && command -v ssh >/dev/null 2>&1; then
    CONTAINER_IP="$(get_container_ip)"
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
fi

# ---------------------------------------------------------------------------
# 3. Optional Host Proxy Devices
# ---------------------------------------------------------------------------
section "Optional Host Proxy Devices"

if [[ "$SKIP_PROXIES" == true ]]; then
  skip "host proxy device checks" "skipped by flag (--skip-proxies)"
else
  DEV_LIST="$(incus config device list "$TARGET_CONTAINER" 2>/dev/null || true)"
  if grep -qx "rdp" <<<"$DEV_LIST"; then
    pass "Incus 'rdp' host proxy device attached"
  else
    skip "Incus 'rdp' host proxy device" "container was not provisioned with --proxy-rdp-host-port"
  fi

  if grep -qx "ssh" <<<"$DEV_LIST"; then
    pass "Incus 'ssh' host proxy device attached"
  else
    skip "Incus 'ssh' host proxy device" "container was not provisioned with --proxy-ssh-host-port"
  fi
fi

# ---------------------------------------------------------------------------
# 3b. Resource Limits & Egress-Only Network ACL
# ---------------------------------------------------------------------------
section "Resource Limits & Egress-Only Network ACL"

if [[ "$SKIP_LIMITS" == true ]]; then
  skip "resource limits & egress-only ACL checks" "skipped by flag (--skip-limits)"
else
  CFG_CPU="$(incus config get "$TARGET_CONTAINER" limits.cpu 2>/dev/null || true)"
  if [[ -n "$CFG_CPU" ]]; then
    if [[ "$CFG_CPU" =~ ^[0-9]+$ ]]; then
      CT_NPROC="$(ct_exec nproc 2>/dev/null || true)"
      assert_eq "CPU limit enforced inside container (limits.cpu=${CFG_CPU})" "$CFG_CPU" "$CT_NPROC"
    else
      pass "CPU limit configured on container (limits.cpu=${CFG_CPU})"
    fi
  else
    skip "CPU limit check" "container has no limits.cpu configured (--cpu)"
  fi

  CFG_MEM="$(incus config get "$TARGET_CONTAINER" limits.memory 2>/dev/null || true)"
  if [[ -n "$CFG_MEM" ]]; then
    CT_MEM_MB="$(ct_exec bash -c "free -m | awk '/^Mem:/ {print \$2}'" 2>/dev/null || true)"
    if [[ "$CFG_MEM" =~ ^([0-9]+)[Gg][Ii]?[Bb]$ && -n "$CT_MEM_MB" ]]; then
      EXPECTED_MB="$((BASH_REMATCH[1] * 1024))"
      # Allow +/- 10% for GiB vs GB / kernel rounding
      if ((CT_MEM_MB >= (EXPECTED_MB * 90 / 100) && CT_MEM_MB <= (EXPECTED_MB * 110 / 100))); then
        pass "memory limit enforced inside container (limits.memory=${CFG_MEM}, observed ${CT_MEM_MB} MiB)"
      else
        fail "memory limit enforced inside container (limits.memory=${CFG_MEM})" "observed ${CT_MEM_MB} MiB, expected ~${EXPECTED_MB} MiB"
      fi
    else
      pass "memory limit configured on container (limits.memory=${CFG_MEM})"
    fi
  else
    skip "memory limit check" "container has no limits.memory configured (--memory)"
  fi

  CFG_MEMLOCK="$(incus config get "$TARGET_CONTAINER" limits.kernel.memlock 2>/dev/null || true)"
  if [[ -n "$CFG_MEMLOCK" ]]; then
    CT_PID1_MEMLOCK="$(ct_exec bash -c "awk '/^Max locked memory/ {print \$4 \":\" \$5}' /proc/1/limits" 2>/dev/null | tr -d '[:space:]' || true)"
    if [[ "$CFG_MEMLOCK" == *:* ]]; then
      EXPECTED_MEMLOCK="$CFG_MEMLOCK"
    else
      EXPECTED_MEMLOCK="${CFG_MEMLOCK}:${CFG_MEMLOCK}"
    fi
    if [[ -n "$CT_PID1_MEMLOCK" ]]; then
      assert_eq "memlock limit enforced on container PID 1 (limits.kernel.memlock=${CFG_MEMLOCK})" \
        "$EXPECTED_MEMLOCK" "$CT_PID1_MEMLOCK"
    else
      pass "memlock limit configured on container (limits.kernel.memlock=${CFG_MEMLOCK})"
    fi
  else
    skip "memlock limit check" "container has no limits.kernel.memlock configured (--memlock)"
  fi

  CFG_STORAGE="$(incus config device get "$TARGET_CONTAINER" root size 2>/dev/null || true)"
  if [[ -n "$CFG_STORAGE" ]]; then
    pass "root disk storage quota configured (root size=${CFG_STORAGE})"
  else
    skip "storage quota check" "container has no root disk size quota configured (--storage)"
  fi

  CFG_ACLS="$(incus config device get "$TARGET_CONTAINER" eth0 security.acls 2>/dev/null || true)"
  if [[ -n "$CFG_ACLS" ]]; then
    FIRST_ACL="${CFG_ACLS%%,*}"
    ACL_YAML="$(incus network acl show "$FIRST_ACL" 2>/dev/null || true)"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv4 10.0.0.0/8" "$ACL_YAML" "destination: 10.0.0.0/8"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv4 172.16.0.0/12" "$ACL_YAML" "destination: 172.16.0.0/12"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv4 192.168.0.0/16" "$ACL_YAML" "destination: 192.168.0.0/16"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv4 100.64.0.0/10" "$ACL_YAML" "destination: 100.64.0.0/10"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv4 169.254.0.0/16" "$ACL_YAML" "destination: 169.254.0.0/16"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv6 fc00::/7" "$ACL_YAML" "destination: fc00::/7"
    assert_contains "egress-only ACL '${FIRST_ACL}' blocks IPv6 fe80::/10" "$ACL_YAML" "destination: fe80::/10"

    assert_succeeds "egress-only container can reach public internet (HTTPS)" \
      ct_exec curl -fsSI --max-time 10 https://fedoraproject.org

    GW_V4="$(ct_exec bash -c "ip -4 route show default | awk '{print \$3; exit}'" 2>/dev/null || true)"
    if [[ -n "$GW_V4" ]]; then
      assert_fails "egress-only blocks private IPv4 gateway (${GW_V4}:80)" \
        ct_exec curl -fsSI --max-time 2 "http://${GW_V4}:80"
    fi
    assert_fails "egress-only blocks private IPv4 RFC 1918 (192.168.1.1:80)" \
      ct_exec bash -c 'timeout 2 bash -c "</dev/tcp/192.168.1.1/80"'
    assert_fails "egress-only blocks link-local / metadata IPv4 (169.254.169.254:80)" \
      ct_exec bash -c 'timeout 2 bash -c "</dev/tcp/169.254.169.254/80"'

    GW_V6="$(ct_exec bash -c "ip -6 route show default | awk '{print \$3; exit}'" 2>/dev/null || true)"
    if [[ -n "$GW_V6" && "$GW_V6" == f* ]]; then
      assert_fails "egress-only blocks private IPv6 ULA/link-local gateway ([${GW_V6}]:80)" \
        ct_exec curl -6 -fsSI --max-time 2 "http://[${GW_V6}]:80"
    else
      assert_fails "egress-only blocks private IPv6 ULA ([fc00::1]:80)" \
        ct_exec curl -6 -fsSI --max-time 2 "http://[fc00::1]:80"
    fi
  else
    skip "egress-only Network ACL checks" "container was not provisioned with --egress-only"
  fi
fi

# ---------------------------------------------------------------------------
# 4. Dev Tools, uv, conda/mamba, ssh-agent & VS Code
# ---------------------------------------------------------------------------
section "Dev Tools, uv, conda/mamba, ssh-agent & VS Code"

if [[ "$SKIP_SSH" != true ]]; then
  assert_succeeds "ssh-agent.socket is enabled" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-enabled ssh-agent.socket
  assert_succeeds "ssh-agent.socket is listening" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-active ssh-agent.socket
  # shellcheck disable=SC2016
  assert_succeeds "SSH_AUTH_SOCK is exported in login shells" \
    ct_user_exec '[[ -S "${SSH_AUTH_SOCK:-}" ]]'
  # shellcheck disable=SC2016
  assert_succeeds "profile preserves a forwarded agent" \
    ct_user_exec 'export SSH_AUTH_SOCK=/tmp/forwarded-agent; source /etc/profile.d/ssh-agent.sh; [[ "$SSH_AUTH_SOCK" == /tmp/forwarded-agent ]]'
  assert_succeeds "SSH adds used keys to the agent by default" \
    ct_user_exec 'ssh -G -T example.invalid | grep -Ex "addkeystoagent (yes|true)"'
fi

if [[ "$SKIP_DEV_TOOLS" == true ]]; then
  skip "dev tools checks" "skipped by flag (--skip-dev-tools)"
elif ct_exec rpm -q git fastfetch htop rust cargo uv conda mamba >/dev/null 2>&1; then
  assert_succeeds "git, fastfetch, htop, uv, conda, mamba, rust, node, npm, and C/C++ build tools installed" \
    ct_user_exec 'command -v git fastfetch htop uv conda mamba micromamba rustc cargo clippy-driver rustfmt node npm npx gcc g++ clang make cmake ninja meson >/dev/null'
  assert_succeeds "nodejs and nodejs-npm system packages are installed" \
    ct_exec rpm -q nodejs nodejs-npm
  assert_succeeds "nvm is loaded in user login shell" \
    ct_user_exec 'type nvm >/dev/null 2>&1 && nvm --version >/dev/null'
  # shellcheck disable=SC2016
  assert_succeeds "default node and npm resolve from user-writable nvm installation" \
    ct_user_exec '[[ "$(command -v node)" == "$HOME/.nvm/"* && "$(command -v npm)" == "$HOME/.nvm/"* ]]'
  # shellcheck disable=SC2016
  assert_succeeds "npm global bin directory is writable and on PATH" \
    ct_user_exec 'npm_bin="$(npm prefix -g)/bin"; [[ -w "$npm_bin" && ":$PATH:" == *":$npm_bin:"* ]]'
  # shellcheck disable=SC2016
  assert_succeeds "cargo bin directory (~/.cargo/bin) is on PATH" \
    ct_user_exec '[[ -d "$HOME/.cargo/bin" && ":$PATH:" == *":$HOME/.cargo/bin:"* ]]'
  assert_succeeds "nvm and cargo environment.d configs exist for Plasma graphical sessions" \
    ct_exec test -f "/home/${TARGET_USER}/.config/environment.d/cargo.conf" -a -f "/home/${TARGET_USER}/.config/environment.d/nvm.conf" -a -d "/home/${TARGET_USER}/.nvm/current-bin"
else
  skip "dev tools checks" "dev tools not installed in container (--no-dev-tools)"
fi

if [[ "$SKIP_VSCODE" == true ]]; then
  skip "VS Code check" "skipped by flag (--skip-vscode)"
elif ct_exec rpm -q code >/dev/null 2>&1; then
  assert_succeeds "VS Code (code --version) works" \
    ct_user_exec 'code --version >/dev/null'
  assert_succeeds "VS Code is pinned in Kickoff Start Menu favorites config" \
    ct_exec grep -qE 'com\.microsoft\.VSCode\.desktop|code\.desktop' "/home/${TARGET_USER}/.config/kicker-extra-favoritesrc"
else
  skip "VS Code check" "VS Code not installed in container (--no-vscode)"
fi

if ct_exec test -x /opt/antigravity/antigravity; then
  assert_succeeds "Google Antigravity App launcher and binary installed" \
    ct_exec test -x /usr/local/bin/antigravity -a -f /usr/share/applications/antigravity.desktop
  assert_succeeds "Google Antigravity PNG icon extracted to /usr/share/pixmaps/antigravity.png" \
    ct_exec test -s /usr/share/pixmaps/antigravity.png
  assert_contains "Google Antigravity desktop launcher references Icon=antigravity" \
    "$(ct_exec cat /usr/share/applications/antigravity.desktop 2>/dev/null || true)" "Icon=antigravity"
  assert_succeeds "Google Antigravity hicolor theme icon installed" \
    ct_exec bash -c 'compgen -G "/usr/share/icons/hicolor/*/apps/antigravity.png" >/dev/null'
  assert_succeeds "Google Antigravity is pinned in Kickoff Start Menu favorites config" \
    ct_exec grep -q 'antigravity\.desktop' "/home/${TARGET_USER}/.config/kicker-extra-favoritesrc"
  assert_succeeds "Google Antigravity CLI (agy --version) works" \
    ct_user_exec 'agy --version >/dev/null'
else
  skip "Google Antigravity check" "Google Antigravity not installed in container (opt-in via --antigravity)"
fi

assert_contains "Firefox policy opts out of Fedora default bookmarks" \
  "$(ct_exec cat /etc/firefox/policies/policies.json 2>/dev/null || true)" '"NoDefaultBookmarks": true'

# shellcheck disable=SC2016
CT_FEDORA_VER_CORE="$(ct_exec bash -c '. /etc/os-release && printf "%s" "$VERSION_ID"' 2>/dev/null || true)"
if [[ "$CT_FEDORA_VER_CORE" =~ ^[0-9]+$ ]] && ((CT_FEDORA_VER_CORE >= 45)); then
  assert_succeeds "openssl3-libs is installed by default on Fedora ${CT_FEDORA_VER_CORE}" \
    ct_exec rpm -q openssl3-libs
  assert_succeeds "libssl.so.3 is registered in ldconfig" \
    ct_exec bash -c "ldconfig -p | grep -q 'libssl\\.so\\.3'"
fi

if ct_exec rpm -q chromium >/dev/null 2>&1 || ct_exec rpm -q firefox >/dev/null 2>&1; then
  assert_succeeds "Chromium and Firefox installed" \
    ct_exec rpm -q chromium firefox
  assert_not_contains "Chromium master_preferences removes Fedora start page" \
    "$(ct_exec cat /etc/chromium/master_preferences 2>/dev/null || true)" "fedoraproject.org/start"
  if [[ "$(ct_exec uname -m 2>/dev/null | tr -d '\r\n')" == "x86_64" ]]; then
    assert_succeeds "Google Chrome installed (x86_64)" \
      ct_exec rpm -q google-chrome-stable
  else
    skip "Google Chrome check" "Google Chrome RPM is x86_64-only"
  fi
else
  skip "web browsers check" "browsers not installed in container (opt-in via --browsers)"
fi

if ct_exec rpm -q ffmpeg >/dev/null 2>&1; then
  assert_succeeds "RPM Fusion non-free codec tools installed (x264, x265, fdk-aac, lame)" \
    ct_exec rpm -q x264 x265 fdk-aac lame opus-tools svt-av1 gstreamer1-plugins-bad-freeworld gstreamer1-plugins-ugly
  FFMPEG_ENCODERS="$(ct_exec ffmpeg -hide_banner -encoders 2>/dev/null || true)"
  assert_contains "full FFmpeg includes libx264 encoder" "$FFMPEG_ENCODERS" "libx264"
  assert_contains "full FFmpeg includes libx265 encoder" "$FFMPEG_ENCODERS" "libx265"
else
  skip "non-free FFmpeg check" "non-free FFmpeg not installed in container (opt-in via --nonfree-ffmpeg)"
fi

# ---------------------------------------------------------------------------
# 5. Isolated Docker
# ---------------------------------------------------------------------------
section "Isolated Docker"

if [[ "$SKIP_DOCKER" == true ]]; then
  skip "isolated Docker checks" "skipped by flag (--skip-docker)"
elif ct_exec rpm -q moby-engine >/dev/null 2>&1; then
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

# ---------------------------------------------------------------------------
# 6. GPU, Vulkan, VA-API & NVIDIA/CUDA (Host-Hardware Gated)
# ---------------------------------------------------------------------------
section "GPU, Vulkan, VA-API & NVIDIA/CUDA (Host-Hardware Gated)"

# >>> BEGIN WORKAROUND: kpipewire-vulkan
host_has_vulkan_video_encode() {
  command -v vulkaninfo >/dev/null 2>&1 || return 1
  grep -q 'VK_KHR_video_encode_h264' <<<"$(vulkaninfo 2>/dev/null || true)"
}

assert_kpipewire_vulkan_krdp_maps() {
  local suffix="${1:-}"
  local krdp_pid krdp_maps
  krdp_pid="$(ct_exec pgrep -x krdpserver 2>/dev/null | head -n 1 || true)"
  if [[ -n "$krdp_pid" ]]; then
    krdp_maps="$(ct_exec cat "/proc/${krdp_pid}/maps" 2>/dev/null || true)"
    assert_contains "running krdpserver maps /usr/local/lib64/libKPipeWireRecord.so.6${suffix}" \
      "$krdp_maps" "/usr/local/lib64/libKPipeWireRecord.so.6"
    assert_not_contains "running krdpserver does not map stock /usr/lib64/libKPipeWireRecord.so.6${suffix}" \
      "$krdp_maps" "/usr/lib64/libKPipeWireRecord.so.6"
    assert_contains "running krdpserver maps local FFmpeg-git libavcodec${suffix}" \
      "$krdp_maps" "/usr/local/ffmpeg-git/lib64/libavcodec.so"
  elif [[ "$SKIP_KRDP" != true ]]; then
    fail "running krdpserver maps /usr/local/lib64/libKPipeWireRecord.so.6${suffix}" "krdpserver process not found"
  fi
}

assert_kpipewire_vulkan_post_reboot() {
  local suffix="${1:-}"
  local kpw_lib_path svc_active svc_result
  svc_active="$(ct_exec systemctl is-active kpipewire-vulkan-ldconfig.service 2>/dev/null || true)"
  assert_eq "kpipewire-vulkan-ldconfig.service is active${suffix}" "active" "$svc_active"
  svc_result="$(ct_exec systemctl show -p Result --value kpipewire-vulkan-ldconfig.service 2>/dev/null | tr -d '\r' || true)"
  assert_eq "kpipewire-vulkan-ldconfig.service exited with success${suffix}" "success" "$svc_result"
  kpw_lib_path="$(ct_exec bash -c "ldconfig -p | awk '/libKPipeWireRecord\\.so\\.6 /{print \$NF; exit}'" 2>/dev/null || true)"
  assert_eq "ldconfig -p resolves libKPipeWireRecord.so.6 to /usr/local/lib64/libKPipeWireRecord.so.6${suffix}" \
    "/usr/local/lib64/libKPipeWireRecord.so.6" \
    "$kpw_lib_path"
  assert_kpipewire_vulkan_krdp_maps "$suffix"
}

run_krdp_vulkan_video_probe() {
  local suffix="${1:-}"
  local vk_rdp_bin vk_rdp_host vk_rdp_port vk_log_since vk_env_args vk_force_arg krdp_vk_log vk_fail_before
  if ! host_has_vulkan_video_encode; then
    skip "KRdp Vulkan Video encoding check${suffix}" "host GPU does not advertise VK_KHR_video_encode_h264"
    return 0
  elif [[ "$CREATED_EPHEMERAL" != true && -z "$TARGET_PASSWORD" ]]; then
    skip "KRdp Vulkan Video encoding check${suffix}" "pass --password <pass> when testing an existing container"
    return 0
  elif ! command -v gcc >/dev/null 2>&1 || ! command -v pkg-config >/dev/null 2>&1 || ! pkg-config --exists freerdp3 freerdp-client3 winpr3 2>/dev/null; then
    skip "KRdp Vulkan Video encoding check${suffix}" "requires gcc, pkg-config, and freerdp-devel on host"
    return 0
  fi

  vk_rdp_bin="${TMP_TEST_DIR}/rdp-visual-test"
  # shellcheck disable=SC2046
  if [[ -x "$vk_rdp_bin" ]] || gcc -O2 -Wall -Wextra -o "$vk_rdp_bin" "${SCRIPT_DIR}/helpers/rdp-visual-test.c" $(pkg-config --cflags --libs freerdp3 freerdp-client3 winpr3) 2>&1; then
    vk_rdp_host=""
    vk_rdp_port=3389
    if [[ -n "$TEST_RDP_PROXY_PORT" ]]; then
      vk_rdp_host="127.0.0.1"
      vk_rdp_port="$TEST_RDP_PROXY_PORT"
    else
      vk_rdp_host="$(get_container_ip)"
    fi

    if [[ -z "$vk_rdp_host" ]]; then
      skip "KRdp Vulkan Video encoding check${suffix}" "could not determine container IPv4 address"
      return 0
    fi

    if [[ "$SKIP_GPU" == true ]]; then
      ATTACHED_ALL_GPUS=true
      VAAPI_SPEC="auto"
      resolve_vaapi_support
    fi

    vk_log_since="$(ct_exec date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
    # On AMD/Intel hosts that also expose a VA-API encoder, force h264_vulkan;
    # on NVIDIA-only hosts (decode-only VA-API), let kpipewire auto-select h264_vulkan.
    vk_env_args='QT_LOGGING_RULES=kpipewire_vulkan_logging.debug=true;kpipewire_record_logging.debug=true;org.kde.krdp*=true'
    if [[ "${VAAPI_AMD:-false}" == true || "${VAAPI_INTEL:-false}" == true ]]; then
      vk_force_arg='KPIPEWIRE_FORCE_ENCODER=h264_vulkan'
    else
      vk_force_arg=''
    fi

    ct_user_exec "
      export XDG_RUNTIME_DIR=/run/user/\$(id -u)
      export DBUS_SESSION_BUS_ADDRESS=unix:path=\${XDG_RUNTIME_DIR}/bus
      systemctl --user set-environment '${vk_env_args}' ${vk_force_arg}
      systemctl --user restart app-org.kde.krdpserver.service
    " >/dev/null 2>&1 || true

    for _ in $(seq 1 15); do
      ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1 && break
      sleep 1
    done

    assert_succeeds "KRdp accepts H.264 GFX probe session${suffix}" \
      "$vk_rdp_bin" \
      --host "$vk_rdp_host" \
      --port "$vk_rdp_port" \
      --user "$TARGET_USER" \
      --password "$TEST_PASSWORD" \
      --probe-h264 \
      --timeout 20

    krdp_vk_log="$(ct_user_exec "XDG_RUNTIME_DIR=/run/user/\$(id -u) journalctl --user -u app-org.kde.krdpserver.service --since '${vk_log_since}' --no-pager" 2>/dev/null || true)"
    vk_fail_before="$FAIL_COUNT"
    assert_contains "KRdp detects Vulkan Video encoding on GPU${suffix}" "$krdp_vk_log" "Vulkan: video encoding available on"
    assert_contains "KRdp selects h264_vulkan video encoder${suffix}" "$krdp_vk_log" "Using video encoder h264_vulkan"
    assert_not_contains "KRdp FFmpeg version meets >= 9.2 requirement${suffix}" "$krdp_vk_log" "FFmpeg >= 9.2 is required for Vulkan Video encoding"
    assert_not_contains "KRdp required Vulkan filters (hwmap, scale_vulkan) are available${suffix}" "$krdp_vk_log" "required Vulkan filters (hwmap, scale_vulkan) are unavailable"
    assert_not_contains "KRdp configures Vulkan filter graph without error${suffix}" "$krdp_vk_log" "Failed to configure Vulkan filter graph"
    assert_not_contains "KRdp creates Vulkan hardware device context without error${suffix}" "$krdp_vk_log" "Failed to create Vulkan hardware device context"
    assert_not_contains "KRdp does not fall back to software libopenh264${suffix}" "$krdp_vk_log" "libopenh264"
    assert_not_contains "KRdp does not fall back to software libx264${suffix}" "$krdp_vk_log" "libx264"
    assert_not_contains "KRdp encoder creation succeeds${suffix}" "$krdp_vk_log" "No encoder could be created"
    if ((FAIL_COUNT > vk_fail_before)) && [[ -n "$krdp_vk_log" ]]; then
      printf '  [diag] KRdp Vulkan Video journal%s:\n%s\n' "$suffix" "$krdp_vk_log"
    fi

    # Restore default krdpserver environment
    ct_user_exec "
      export XDG_RUNTIME_DIR=/run/user/\$(id -u)
      export DBUS_SESSION_BUS_ADDRESS=unix:path=\${XDG_RUNTIME_DIR}/bus
      systemctl --user unset-environment QT_LOGGING_RULES KPIPEWIRE_FORCE_ENCODER
      systemctl --user restart app-org.kde.krdpserver.service
    " >/dev/null 2>&1 || true
    for _ in $(seq 1 15); do
      ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1 && break
      sleep 1
    done
  else
    fail "build headless FreeRDP 3 client for Vulkan Video probe${suffix}" "gcc compilation failed"
  fi
}
# <<< END WORKAROUND: kpipewire-vulkan

if [[ "$SKIP_GPU" == true ]]; then
  skip "GPU, Vulkan, VA-API & NVIDIA/CUDA checks" "skipped by flag (--skip-gpu)"
else
  if [[ -d /dev/dri ]] && compgen -G "/dev/dri/renderD*" >/dev/null; then
    if command -v vulkaninfo >/dev/null 2>&1 && grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU' <<<"$(vulkaninfo --summary 2>/dev/null || true)"; then
      VULKAN_OUT="$(ct_user_exec 'vulkaninfo --summary' 2>/dev/null || true)"
      if grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU' <<<"$VULKAN_OUT"; then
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

  ATTACHED_ALL_GPUS=true
  VAAPI_SPEC="auto"
  resolve_vaapi_support
  if ct_exec command -v vainfo >/dev/null 2>&1; then
    VAAPI_LABEL="$VAAPI_SUMMARY"
    [[ "$VAAPI_ENABLED" != true ]] && VAAPI_LABEL="generic"
    assert_succeeds "vainfo succeeds inside container (${VAAPI_LABEL})" \
      ct_user_exec 'vainfo --display drm --device /dev/dri/renderD128'
  elif [[ "$VAAPI_ENABLED" == true ]]; then
    skip "VA-API check" "libva-utils/vainfo not installed in container (--no-vaapi)"
  else
    skip "VA-API check" "no VA-API capable GPU detected on host"
  fi

  if host_has_nvidia_gpu; then
    if ! command -v nvidia-container-cli >/dev/null 2>&1; then
      skip "NVIDIA GPU & CUDA checks" "nvidia-container-cli not installed on host"
    else
      assert_succeeds "nvidia-smi works inside container" ct_user_exec 'nvidia-smi'
      assert_succeeds "nvidia-drm_gbm.so symlink exists" ct_exec test -L /usr/lib64/gbm/nvidia-drm_gbm.so

      CUDA_BIN_BUILT=false
      if ct_exec test -x /usr/local/cuda/bin/nvcc; then
        assert_succeeds "CUDA nvcc --version works" ct_user_exec 'nvcc --version >/dev/null'
        assert_succeeds "nvtop is installed in container" ct_user_exec 'command -v nvtop >/dev/null'
        if [[ -f "${SCRIPT_DIR}/helpers/cuda-vector-add.cu" ]]; then
          incus file push "${SCRIPT_DIR}/helpers/cuda-vector-add.cu" "${TARGET_CONTAINER}/tmp/cuda-vector-add.cu" --mode=0644
          NVCC_OUT=""
          if NVCC_OUT="$(ct_user_exec 'nvcc -O2 -allow-unsupported-compiler --cudart static -o /tmp/cuda-vector-add /tmp/cuda-vector-add.cu' 2>&1)"; then
            pass "compile CUDA vector-add program with nvcc"
            CUDA_BIN_BUILT=true
            assert_succeeds "run compiled CUDA vector-add kernel on GPU" \
              ct_user_exec '/tmp/cuda-vector-add'
          else
            fail "compile CUDA vector-add program with nvcc" "command failed: ${NVCC_OUT}"
          fi
        else
          fail "CUDA vector-add helper exists" "missing tests/helpers/cuda-vector-add.cu"
        fi
      else
        skip "CUDA toolkit, nvtop & GPU compute checks" "NVIDIA support tools not installed in container (--no-cuda)"
      fi

      if [[ "$SKIP_DOCKER" == true ]]; then
        skip "Docker NVIDIA GPU passthrough checks" "skipped by flag (--skip-docker)"
      elif ct_exec rpm -q moby-engine >/dev/null 2>&1 && ct_exec rpm -q nvidia-container-toolkit >/dev/null 2>&1; then
        assert_succeeds "nvidia-container-toolkit is installed in container" \
          ct_exec rpm -q nvidia-container-toolkit
        assert_succeeds "Docker daemon configured with nvidia runtime" \
          ct_exec grep -q '"nvidia"' /etc/docker/daemon.json
        assert_succeeds "nvidia-container-runtime sets no-cgroups = true" \
          ct_exec grep -qE '^no-cgroups[[:space:]]*=[[:space:]]*true' /etc/nvidia-container-runtime/config.toml

        if [[ "$WITH_DOCKER_RUN" == true ]]; then
          # shellcheck disable=SC2016
          CT_FEDORA_VER="$(ct_exec bash -c '. /etc/os-release && printf "%s" "$VERSION_ID"' 2>/dev/null || printf '%s' "$FEDORA_VERSION")"
          CUDA_DOCKER_IMAGE="registry.fedoraproject.org/fedora:${CT_FEDORA_VER}"
          assert_succeeds "Docker --gpus all exposes NVIDIA GPU (nvidia-smi)" \
            ct_user_exec "docker run --rm --gpus all -e NVIDIA_DRIVER_CAPABILITIES=compute,utility '${CUDA_DOCKER_IMAGE}' nvidia-smi >/dev/null"
          if [[ "$CUDA_BIN_BUILT" == true ]]; then
            assert_succeeds "Docker --gpus all runs compiled CUDA vector-add kernel on GPU" \
              ct_user_exec "docker run --rm --gpus all -e NVIDIA_DRIVER_CAPABILITIES=compute,utility -v /tmp/cuda-vector-add:/cuda-vector-add:ro '${CUDA_DOCKER_IMAGE}' /cuda-vector-add"
          else
            skip "Docker --gpus all CUDA kernel test" "CUDA vector-add binary was not built (--no-cuda or nvcc failed)"
          fi
        else
          skip "Docker --gpus all GPU & CUDA runtime tests" "slow network test (pass --with-docker-run or --all to enable)"
        fi
      else
        skip "Docker NVIDIA GPU passthrough checks" "Docker not installed in container (--no-docker)"
      fi

      ct_exec rm -f /tmp/cuda-vector-add /tmp/cuda-vector-add.cu >/dev/null 2>&1 || true
    fi
  else
    skip "NVIDIA GPU & CUDA checks" "no NVIDIA GPU detected on host"
  fi

  # >>> BEGIN WORKAROUND: kpipewire-vulkan
  KPW_OVERRIDE_INSTALLED=false
  if ct_exec test -e /usr/local/lib64/libKPipeWireRecord.so.6; then
    KPW_OVERRIDE_INSTALLED=true
  fi
  KPW_LIB_PATH="$(ct_exec bash -c "ldconfig -p | awk '/libKPipeWireRecord\\.so\\.6 /{print \$NF; exit}'" 2>/dev/null || true)"
  if [[ "$KPW_OVERRIDE_INSTALLED" == true ]]; then
    assert_eq "ldconfig -p resolves libKPipeWireRecord.so.6 to /usr/local/lib64/libKPipeWireRecord.so.6" \
      "/usr/local/lib64/libKPipeWireRecord.so.6" \
      "$KPW_LIB_PATH"
    assert_succeeds "kpipewire-vulkan-ldconfig.service is enabled" \
      ct_exec systemctl is-enabled kpipewire-vulkan-ldconfig.service
    assert_succeeds "kpipewire Vulkan Video override contains h264_vulkan" \
      ct_exec grep -qa 'h264_vulkan' /usr/local/lib64/libKPipeWireRecord.so.6
    KPW_LDD="$(ct_exec ldd /usr/local/lib64/libKPipeWireRecord.so.6 2>/dev/null || true)"
    assert_contains "libKPipeWireRecord links against local FFmpeg-git libavcodec" "$KPW_LDD" "/usr/local/ffmpeg-git/lib64/libavcodec.so"
    assert_contains "libKPipeWireRecord links against local FFmpeg-git libavfilter" "$KPW_LDD" "/usr/local/ffmpeg-git/lib64/libavfilter.so"
    FFMPEG_GIT_FILTERS="$(ct_exec /usr/local/ffmpeg-git/bin/ffmpeg -hide_banner -filters 2>/dev/null || true)"
    assert_contains "local FFmpeg-git includes scale_vulkan filter" "$FFMPEG_GIT_FILTERS" "scale_vulkan"
    assert_contains "local FFmpeg-git includes hwmap filter" "$FFMPEG_GIT_FILTERS" "hwmap"
    assert_kpipewire_vulkan_krdp_maps ""
    if [[ "$KPW_LIB_PATH" == "/usr/local/lib64/libKPipeWireRecord.so.6" ]]; then
      run_krdp_vulkan_video_probe ""
    fi
  elif [[ -n "$KPW_LIB_PATH" ]] && ct_exec bash -c "grep -qa 'h264_vulkan' '${KPW_LIB_PATH}'" 2>/dev/null; then
    pass "kpipewire Vulkan Video override active (${KPW_LIB_PATH})"
    run_krdp_vulkan_video_probe ""
  elif host_has_vulkan_video_encode; then
    skip "KRdp Vulkan Video encoding check" "container uses stock kpipewire (pass -- --workaround-kpipewire-vulkan)"
  else
    skip "KRdp Vulkan Video encoding check" "host GPU does not advertise VK_KHR_video_encode_h264"
  fi
  # <<< END WORKAROUND: kpipewire-vulkan
fi

# ---------------------------------------------------------------------------
# 7. Slow / Opt-in: Headless FreeRDP 3 Visual & Dynamic Resize Test
# ---------------------------------------------------------------------------
section "RDP Visual Painting & Dynamic Resize (Opt-in)"

find_qml_runner() {
  # shellcheck disable=SC2016
  ct_exec bash -c '
    for candidate in qml-qt6 qml6 qml /usr/lib64/qt6/bin/qml; do
      if command -v "$candidate" >/dev/null 2>&1; then
        command -v "$candidate"
        exit 0
      elif [[ -x "$candidate" ]]; then
        printf "%s\n" "$candidate"
        exit 0
      fi
    done
    exit 1
  ' 2>/dev/null
}

if [[ "$WITH_RDP_VISUAL" != true ]]; then
  skip "RDP 4-quadrant visual & dynamic resize test" "slow visual test (pass --with-rdp-visual or --all to enable)"
elif [[ "$CREATED_EPHEMERAL" != true && -z "$TARGET_PASSWORD" ]]; then
  skip "RDP 4-quadrant visual & dynamic resize test" "pass --password <pass> when testing an existing container"
elif ! command -v gcc >/dev/null 2>&1; then
  skip "RDP 4-quadrant visual & dynamic resize test" "'gcc' is not installed on host"
elif ! command -v pkg-config >/dev/null 2>&1; then
  skip "RDP 4-quadrant visual & dynamic resize test" "'pkg-config' is not installed on host"
elif ! pkg-config --exists freerdp3 freerdp-client3 winpr3 2>/dev/null; then
  skip "RDP 4-quadrant visual & dynamic resize test" "FreeRDP 3 development headers (freerdp-devel) not installed on host"
else
  QML_RUNNER="$(find_qml_runner || true)"
  if [[ -z "$QML_RUNNER" && "$CREATED_EPHEMERAL" == true ]]; then
    ct_exec dnf install -y -q qt6-qtdeclarative-devel >/dev/null 2>&1 || true
    QML_RUNNER="$(find_qml_runner || true)"
  fi

  if [[ -z "$QML_RUNNER" ]]; then
    skip "RDP 4-quadrant visual & dynamic resize test" "QML runner (qml-qt6/qml6/qml from qt6-qtdeclarative-devel) not found inside container"
  else
    RDP_HELPER_BIN="${TMP_TEST_DIR}/rdp-visual-test"
    # shellcheck disable=SC2046
    if gcc -O2 -Wall -Wextra -o "$RDP_HELPER_BIN" "${SCRIPT_DIR}/helpers/rdp-visual-test.c" $(pkg-config --cflags --libs freerdp3 freerdp-client3 winpr3) 2>&1; then
      pass "build headless FreeRDP 3 visual test client"

      RDP_HOST=""
      RDP_PORT_TARGET=3389
      if [[ -n "$TEST_RDP_PROXY_PORT" ]]; then
        RDP_HOST="127.0.0.1"
        RDP_PORT_TARGET="$TEST_RDP_PROXY_PORT"
      else
        RDP_HOST="$(get_container_ip)"
      fi

      if [[ -z "$RDP_HOST" ]]; then
        skip "RDP 4-quadrant visual & dynamic resize test" "could not determine container IPv4 address"
      else
        incus file push "${SCRIPT_DIR}/helpers/quadrant-test.qml" "${TARGET_CONTAINER}/tmp/quadrant-test.qml" --mode=0644

        # Launch fullscreen 4-quadrant QML color switcher inside the container's Plasma Wayland session
        ct_user_exec "
          export XDG_RUNTIME_DIR=/run/user/\$(id -u)
          export DBUS_SESSION_BUS_ADDRESS=unix:path=\${XDG_RUNTIME_DIR}/bus
          WAYLAND_DISP=\$(systemctl --user show-environment 2>/dev/null | sed -n 's/^WAYLAND_DISPLAY=//p' | head -n 1)
          if [[ -z \"\$WAYLAND_DISP\" ]]; then
            for s in \"\${XDG_RUNTIME_DIR}\"/wayland-*; do
              [[ -S \"\$s\" ]] && { WAYLAND_DISP=\$(basename \"\$s\"); break; }
            done
          fi
          WAYLAND_DISPLAY=\"\${WAYLAND_DISP:-wayland-0}\" QT_QPA_PLATFORM=wayland nohup '${QML_RUNNER}' /tmp/quadrant-test.qml >/tmp/quadrant-test.log 2>&1 </dev/null &
          echo \$! > /tmp/quadrant-test.pid
        "
        sleep 2

        if "$RDP_HELPER_BIN" \
          --host "$RDP_HOST" \
          --port "$RDP_PORT_TARGET" \
          --user "$TARGET_USER" \
          --password "$TEST_PASSWORD" \
          --initial-w 1280 --initial-h 720 \
          --resize-w 1600 --resize-h 900 \
          --timeout 35; then
          pass "RDP 4-quadrant live painting and dynamic resize (1280x720 -> 1600x900)"
        else
          KRDP_FAIL_LOG="$(ct_exec journalctl --user -M "${TARGET_USER}@" -u app-org.kde.krdpserver.service -n 25 --no-pager 2>/dev/null || true)"
          if [[ -n "$KRDP_FAIL_LOG" ]]; then
            printf '  [diag] Recent krdpserver journal:\n%s\n' "$KRDP_FAIL_LOG"
          fi
          fail "RDP 4-quadrant live painting and dynamic resize (1280x720 -> 1600x900)" "headless FreeRDP 3 client failed"
        fi

        # Clean up QML test window inside container
        # shellcheck disable=SC2016
        ct_user_exec 'if [[ -f /tmp/quadrant-test.pid ]]; then kill "$(cat /tmp/quadrant-test.pid)" 2>/dev/null || true; rm -f /tmp/quadrant-test.pid; fi' >/dev/null 2>&1 || true
        ct_exec rm -f /tmp/quadrant-test.qml /tmp/quadrant-test.log >/dev/null 2>&1 || true
      fi
    else
      fail "build headless FreeRDP 3 visual test client" "gcc compilation failed"
    fi
  fi
fi

# ---------------------------------------------------------------------------
# 8. Slow / Opt-in: Boot Persistence (Container Restart)
# ---------------------------------------------------------------------------
section "Boot Persistence (Container Restart, Opt-in)"

if [[ "$WITH_REBOOT" != true ]]; then
  skip "boot persistence across incus restart" "slow reboot test (pass --with-reboot or --all to enable)"
else
  # 8a. Verify KDE Plasma Log Out automatically restarts the headless session & KRdp
  if [[ "$SKIP_KRDP" != true ]]; then
    KRDP_PID_BEFORE_LOGOUT="$(ct_exec pgrep -x krdpserver 2>/dev/null | head -n 1 || true)"
    # shellcheck disable=SC2016
    ct_user_exec '
      export XDG_RUNTIME_DIR=/run/user/$(id -u)
      export DBUS_SESSION_BUS_ADDRESS=unix:path=${XDG_RUNTIME_DIR}/bus
      busctl --user call org.kde.Shutdown /Shutdown org.kde.Shutdown logout
    ' >/dev/null 2>&1 || true

    LOGOUT_RECOVERED=false
    for _ in $(seq 1 30); do
      KRDP_PID_NOW="$(ct_exec pgrep -x krdpserver 2>/dev/null | head -n 1 || true)"
      if [[ -n "$KRDP_PID_NOW" && "$KRDP_PID_NOW" != "$KRDP_PID_BEFORE_LOGOUT" ]] &&
        ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1; then
        LOGOUT_RECOVERED=true
        break
      fi
      sleep 1
    done
    assert_eq "KDE Plasma Log Out automatically restarts session and KRdp (:3389)" "true" "$LOGOUT_RECOVERED"

    # 8b. Verify KDE Plasma Restart (logoutAndReboot) actually reboots the container
    CT_PID_BEFORE_KDE_REBOOT="$(incus info "$TARGET_CONTAINER" 2>/dev/null | awk '/^PID:/ {print $2}')"
    # shellcheck disable=SC2016
    ct_user_exec '
      export XDG_RUNTIME_DIR=/run/user/$(id -u)
      export DBUS_SESSION_BUS_ADDRESS=unix:path=${XDG_RUNTIME_DIR}/bus
      busctl --user call org.kde.Shutdown /Shutdown org.kde.Shutdown logoutAndReboot
    ' >/dev/null 2>&1 || true

    KDE_REBOOTED=false
    for _ in $(seq 1 30); do
      CT_PID_NOW="$(incus info "$TARGET_CONTAINER" 2>/dev/null | awk '/^PID:/ {print $2}')"
      if [[ -n "$CT_PID_NOW" && "$CT_PID_NOW" != "$CT_PID_BEFORE_KDE_REBOOT" ]]; then
        KDE_REBOOTED=true
        break
      fi
      sleep 1
    done
    assert_eq "KDE Plasma Restart (logoutAndReboot) reboots container" "true" "$KDE_REBOOTED"

    KDE_REBOOT_SSH_UP=false
    KDE_REBOOT_RDP_UP=false
    for _ in $(seq 1 30); do
      [[ "$KDE_REBOOT_SSH_UP" != true ]] && ct_exec bash -c "ss -tln | grep -q ':22 '" >/dev/null 2>&1 && KDE_REBOOT_SSH_UP=true
      [[ "$KDE_REBOOT_RDP_UP" != true ]] && ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1 && KDE_REBOOT_RDP_UP=true
      [[ "$KDE_REBOOT_SSH_UP" == true && "$KDE_REBOOT_RDP_UP" == true ]] && break
      sleep 1
    done
    assert_eq "sshd listens on :22 after in-container KDE Restart" "true" "$KDE_REBOOT_SSH_UP"
    assert_eq "krdpserver listens on :3389 after in-container KDE Restart" "true" "$KDE_REBOOT_RDP_UP"

    # >>> BEGIN WORKAROUND: kpipewire-vulkan
    if ct_exec test -e /usr/local/lib64/libKPipeWireRecord.so.6; then
      assert_kpipewire_vulkan_post_reboot " after in-container KDE Restart"
    fi
    # <<< END WORKAROUND: kpipewire-vulkan
  fi

  # 8c. Verify host-initiated incus restart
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
    if [[ "$EXPECTED_HOST_TIMEZONE" == true && -n "$HOST_TZ_DETECTED" ]]; then
      assert_eq "container timezone (${HOST_TZ_DETECTED}) persists after reboot" \
        "$HOST_TZ_DETECTED" \
        "$(ct_exec timedatectl show -p Timezone --value 2>/dev/null | tr -d '\r' || true)"
    fi

    # >>> BEGIN WORKAROUND: kpipewire-vulkan
    if ct_exec test -e /usr/local/lib64/libKPipeWireRecord.so.6; then
      assert_kpipewire_vulkan_post_reboot " after incus restart"
      if host_has_nvidia_gpu && command -v nvidia-container-cli >/dev/null 2>&1; then
        assert_succeeds "NVIDIA libraries remain present in ldconfig after incus restart" \
          ct_exec bash -c "ldconfig -p | grep -q 'libnvidia-allocator\\.so\\.1'"
      fi
      if [[ "$SKIP_KRDP" != true ]]; then
        run_krdp_vulkan_video_probe " after incus restart"
      fi
    fi
    # <<< END WORKAROUND: kpipewire-vulkan
  else
    fail "restart container for boot persistence check" "incus restart failed"
  fi
fi

print_summary "Integration Tests"
