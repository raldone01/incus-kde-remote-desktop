#!/usr/bin/env bash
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
  if [[ -z "$QML_RUNNER" && ("$CREATED_EPHEMERAL" == true || -n "${KDE_TEST_KEY:-}") ]]; then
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
