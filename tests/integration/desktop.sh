#!/usr/bin/env bash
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

  for _ in {1..20}; do
    PK_NET_STATE="$(ct_exec busctl get-property org.freedesktop.PackageKit /org/freedesktop/PackageKit org.freedesktop.PackageKit NetworkState 2>/dev/null | awk '{print $2}' || true)"
    if [[ "$PK_NET_STATE" =~ ^[0-9]+$ && "$PK_NET_STATE" -ge 2 ]]; then break; fi
    sleep 1
  done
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
