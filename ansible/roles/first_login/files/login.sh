#!/usr/bin/env bash
set -euo pipefail
IFS= read -r USER_PASS
printf '%s:%s\n' "$USERNAME" "$USER_PASS" | chpasswd
# Ensure SSH authorized_keys ownership/permissions after transferring keys
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.ssh"
chmod 700 "/home/${USERNAME}/.ssh"
chmod 600 "/home/${USERNAME}/.ssh/authorized_keys"

# Incus Fedora containers manage eth0 via systemd-networkd. KDE Plasma pulls in
# NetworkManager as a dependency and enables it, causing NetworkManager to mark
# eth0 as externally managed and stay in CONNECTED_LOCAL (limited connectivity).
# That makes GLib GNetworkMonitor (PackageKit -> DNF cacheonly) and Qt6
# QNetworkInformation (KDE Discover) treat the container as offline. Disable and
# mask NetworkManager so GLib/Qt fall back to netlink monitoring over systemd-networkd.
for nm_unit in NetworkManager.service NetworkManager-wait-online.service NetworkManager-dispatcher.service; do
  if systemctl list-unit-files "$nm_unit" >/dev/null 2>&1; then
    systemctl disable --now "$nm_unit" 2>/dev/null || true
    systemctl mask "$nm_unit" 2>/dev/null || true
  fi
done

if [[ "$INSTALL_DEV_TOOLS" == true ]]; then
  mkdir -p "/home/${USERNAME}/.cargo/bin"
  chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.cargo"
fi

# When only NVIDIA VA-API is present (no Intel/AMD VA-API encoder), point libva at nvidia_drv_video.so
if [[ "$VAAPI_NVIDIA" == true && "$VAAPI_AMD" == false && "$VAAPI_INTEL" == false ]]; then
  cat <<'EOF' >"/home/${USERNAME}/.config/environment.d/vaapi.conf"
LIBVA_DRIVER_NAME=nvidia
EOF
fi

# Generate a persistent self-signed TLS certificate for KRdp
if [[ ! -f "/home/${USERNAME}/.config/krdp/tls.crt" || ! -f "/home/${USERNAME}/.config/krdp/tls.key" ]]; then
  openssl req -x509 -newkey rsa:2048 -nodes \
    -keyout "/home/${USERNAME}/.config/krdp/tls.key" \
    -out "/home/${USERNAME}/.config/krdp/tls.crt" \
    -days 3650 \
    -subj "/CN=${CONTAINER_NAME}" 2>/dev/null
  chmod 600 "/home/${USERNAME}/.config/krdp/tls.key"
  chmod 644 "/home/${USERNAME}/.config/krdp/tls.crt"
fi

# Disable screen locker and idle dimming/suspend for headless remote desktop sessions
cat <<'EOF' >"/home/${USERNAME}/.config/kscreenlockerrc"
[Daemon]
Autolock=false
LockOnResume=false
EOF

cat <<'EOF' >"/home/${USERNAME}/.config/powerdevilrc"
[AC][Display]
DimDisplayWhenIdle=false
TurnOffDisplayWhenIdle=false

[AC][SuspendAndShutdown]
AutoSuspendAction=0
EOF

# Disable floating panel and floating applets ("Floating: Disabled") by default
# via a one-time Plasma startup update script so users can still change it later.
mkdir -p /usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates
cat <<'EOF' >/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js
for (const panel of panels()) {
    panel.floating = false;
    panel.floatingApplets = false;
}
EOF
chmod 644 /usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js

# Configure Dolphin to show hidden files by default across all folders
mkdir -p "/home/${USERNAME}/.local/share/dolphin/view_properties/global"
cat <<'EOF' >"/home/${USERNAME}/.config/dolphinrc"
[General]
GlobalViewProps=true
Version=202
ViewPropsTimestamp=2025,1,1,0,0,0
EOF

cat <<'EOF' >"/home/${USERNAME}/.local/share/dolphin/view_properties/global/.directory"
[Dolphin]
Timestamp=2026,1,1,0,0,0
Version=4

[Settings]
HiddenFilesShown=true
EOF

# Pin VS Code and/or Google Antigravity to the KDE Plasma Start Menu (Kickoff) Favorites by default
# via KConfig cascade over Fedora's /usr/share/kde-settings/.../kicker-extra-favoritesrc.
# Kickoff only reads this when initializing a fresh user's favorites, so later user edits persist.
KICKER_APPEND_FAVORITES=()
if [[ -f /usr/share/applications/com.microsoft.VSCode.desktop ]]; then
  KICKER_APPEND_FAVORITES+=(com.microsoft.VSCode.desktop)
elif [[ -f /usr/share/applications/code.desktop ]]; then
  KICKER_APPEND_FAVORITES+=(code.desktop)
fi
if [[ -f /usr/share/applications/antigravity.desktop ]]; then
  KICKER_APPEND_FAVORITES+=(antigravity.desktop)
fi
if [[ ${#KICKER_APPEND_FAVORITES[@]} -gt 0 ]]; then
  (
    IFS=';'
    cat <<EOF >"/home/${USERNAME}/.config/kicker-extra-favoritesrc"
[General]
Append=${KICKER_APPEND_FAVORITES[*]}
EOF
  )
fi

# Opt out of Fedora's default Firefox bookmarks (Fedora Docs, Fedora Magazine, etc.)
# and Fedora Start Page homepage/pinned new-tab tile via Firefox Enterprise Policies.
# Status="default" keeps homepage/new-tab editable by the user and survives RPM upgrades.
mkdir -p /etc/firefox/policies
cat <<'EOF' >/etc/firefox/policies/policies.json
{
  "policies": {
    "NoDefaultBookmarks": true,
    "Preferences": {
      "browser.startup.homepage": {
        "Value": "about:home",
        "Status": "default"
      },
      "browser.newtabpage.pinned": {
        "Value": "[]",
        "Status": "default"
      }
    }
  }
}
EOF
chmod 644 /etc/firefox/policies/policies.json

# Configure KWin Wayland to run with a virtual framebuffer at the requested physical resolution.
# Do NOT pass --scale to kwin_wayland --virtual: KWin multiplies the virtual output's physical
# pixel dimensions by --scale while leaving the output scale at 1. Instead, pre-seed
# kwinoutputconfig.json so KWin applies the requested integer/fractional scale natively on
# first boot (and preserves any later changes made in System Settings).

printf '%s\n' "$KWIN_OUTPUT_CONFIG_JSON" >"/home/${USERNAME}/.config/kwinoutputconfig.json"

chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config" "/home/${USERNAME}/.local"
loginctl enable-linger "$USERNAME"

# Wait for the lingering user manager to become active
for _ in $(seq 1 20); do
  STATE="$(systemctl --user -M "${USERNAME}@" is-system-running 2>/dev/null || true)"
  if [[ "$STATE" == "running" || "$STATE" == "degraded" ]]; then
    break
  fi
  sleep 1
done

systemctl --user -M "${USERNAME}@" daemon-reload
if [[ "$INSTALL_DEV_TOOLS" == true ]]; then
  systemctl --user -M "${USERNAME}@" enable --now ssh-agent.socket
fi

# Initialize KDE Wallet (kdewallet) with the user's account password before starting
# Plasma so KWallet skips the first-use wizard and matches the user's Linux/RDP password.
USER_UID="$(id -u "$USERNAME")"
systemctl --user -M "${USERNAME}@" start dbus.socket 2>/dev/null || true
for _ in $(seq 1 20); do
  [[ -S "/run/user/${USER_UID}/bus" ]] && break
  sleep 0.5
done
if [[ ! -S "/run/user/${USER_UID}/bus" ]]; then
  unset USER_PASS
  echo "ERROR: User D-Bus session socket /run/user/${USER_UID}/bus did not appear; cannot initialize KDE Wallet." >&2
  exit 1
fi
KWALLET_INIT_PY="$(mktemp /tmp/init-kwallet.XXXXXX.py)"
trap 'rm -f "$KWALLET_INIT_PY"; unset USER_PASS' EXIT
cp /root/incus-kde-wallet.py "$KWALLET_INIT_PY"
chmod 0644 "$KWALLET_INIT_PY"
printf '%s' "$USER_PASS" | runuser -u "$USERNAME" -- env \
  "HOME=/home/${USERNAME}" \
  "USER=${USERNAME}" \
  "XDG_RUNTIME_DIR=/run/user/${USER_UID}" \
  "DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/${USER_UID}/bus" \
  python3 "$KWALLET_INIT_PY"
rm -f "$KWALLET_INIT_PY"
unset USER_PASS
trap - EXIT

systemctl --user -M "${USERNAME}@" enable plasma-headless-session.service
systemctl --user -M "${USERNAME}@" enable app-org.kde.krdpserver.service
systemctl --user -M "${USERNAME}@" start plasma-headless-session.service
