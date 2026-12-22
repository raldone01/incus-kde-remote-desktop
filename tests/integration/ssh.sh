#!/usr/bin/env bash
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
        "$(ssh -i "$TEST_SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "${TARGET_USER}@${CONTAINER_IP}" whoami 2>/dev/null || true)"
      assert_fails "SSH login rejected for root" \
        ssh -i "$TEST_SSH_KEY" -o IdentitiesOnly=yes -o BatchMode=yes -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "root@${CONTAINER_IP}" whoami
      assert_fails "SSH login rejected without key (password auth disabled)" \
        ssh -o BatchMode=yes -o PubkeyAuthentication=no -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o ConnectTimeout=5 "${TARGET_USER}@${CONTAINER_IP}" whoami
    else
      skip "live SSH client tests" "could not determine container IPv4 address"
    fi
  else
    skip "live SSH client tests" "requires ephemeral test key and host 'ssh' client"
  fi
fi
