#!/usr/bin/env bash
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
    if requested kpipewire_vulkan ct_exec test -e /usr/local/lib64/libKPipeWireRecord.so.6; then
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
    if requested kpipewire_vulkan ct_exec test -e /usr/local/lib64/libKPipeWireRecord.so.6; then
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
