#!/usr/bin/env bash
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
