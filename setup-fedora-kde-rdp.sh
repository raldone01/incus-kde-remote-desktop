#!/usr/bin/env bash
set -euo pipefail

# Setup a Fedora Incus container running a headless KDE Plasma Wayland session
# exposed over RDP (port 3389 by default) via KRdp with dynamic window resizing.

CONTAINER_NAME="${CONTAINER_NAME:-fedora-kde-rdp}"
USERNAME="${USERNAME:-kdeuser}"
RESOLUTION="${RESOLUTION:-hd}"
SCALE="${SCALE:-1}"
RDP_PORT="${RDP_PORT:-3389}"
LISTEN_ADDRESS="${LISTEN_ADDRESS:-0.0.0.0}"
FEDORA_VERSION="${FEDORA_VERSION:-45}"
PASSWORD_FILE_REL="${PASSWORD_FILE_REL:-.config/krdp/password.txt}"
ATTACH_GPU=true
RECREATE=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Create and configure a Fedora Incus container running a KDE Plasma Wayland
desktop exposed over RDP (KRdp) with dynamic RDP window resizing.

Options:
  -n, --name <name>             Incus container name (default: ${CONTAINER_NAME})
  -u, --user <username>         Linux & RDP username inside container (default: ${USERNAME})
  -r, --resolution <preset>     Initial display resolution: hd (1920x1080),
                                4k (3840x2160), or WIDTHxHEIGHT (default: ${RESOLUTION})
  -s, --scale <factor>          Wayland display scale factor (default: ${SCALE})
  -p, --port <port>             Host TCP port to expose RDP on (default: ${RDP_PORT})
  -l, --listen-address <addr>   Host bind address for RDP proxy (default: ${LISTEN_ADDRESS})
      --fedora-version <ver>    Fedora image version from images: remote (default: ${FEDORA_VERSION})
      --no-gpu                  Do not attach host /dev/dri GPU device to container
      --recreate                Delete existing container with the same name first
  -h, --help                    Show this help message

Environment variables:
  CONTAINER_NAME, USERNAME, RESOLUTION, SCALE, RDP_PORT, LISTEN_ADDRESS,
  FEDORA_VERSION, RDP_PASSWORD (if unset, prompts interactively).

Examples:
  $(basename "$0") -n work-kde -u alice -r hd
  $(basename "$0") -n design-4k -u bob -r 4k -s 2
EOF
}

log() {
  printf '\033[1;34m[setup]\033[0m %s\n' "$*"
}

warn() {
  printf '\033[1;33m[warn]\033[0m %s\n' "$*" >&2
}

err() {
  printf '\033[1;31m[error]\033[0m %s\n' "$*" >&2
  exit 1
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -n|--name)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      CONTAINER_NAME="$2"
      shift 2
      ;;
    -u|--user)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      USERNAME="$2"
      shift 2
      ;;
    -r|--resolution)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      RESOLUTION="$2"
      shift 2
      ;;
    -s|--scale)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      SCALE="$2"
      shift 2
      ;;
    -p|--port)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      RDP_PORT="$2"
      shift 2
      ;;
    -l|--listen-address)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      LISTEN_ADDRESS="$2"
      shift 2
      ;;
    --fedora-version)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      FEDORA_VERSION="$2"
      shift 2
      ;;
    --no-gpu)
      ATTACH_GPU=false
      shift
      ;;
    --recreate)
      RECREATE=true
      shift
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      err "Unknown option: $1 (use --help for usage)"
      ;;
  esac
done

# Validate inputs
[[ "$CONTAINER_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]] \
  || err "Invalid container name '$CONTAINER_NAME'. Use letters, digits, and hyphens."

[[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] \
  || err "Invalid username '$USERNAME'. Use lowercase letters, digits, underscores, or hyphens."

[[ "$USERNAME" != "root" ]] \
  || err "Username must be a non-root user."

[[ "$RDP_PORT" =~ ^[0-9]+$ ]] && (( RDP_PORT >= 1 && RDP_PORT <= 65535 )) \
  || err "Invalid RDP port '$RDP_PORT'."

[[ "$SCALE" =~ ^[0-9]+(\.[0-9]+)?$ ]] \
  || err "Invalid scale factor '$SCALE'."

# Parse resolution preset
case "${RESOLUTION,,}" in
  hd|fhd|1080p)
    WIDTH=1920
    HEIGHT=1080
    ;;
  4k|uhd|2160p)
    WIDTH=3840
    HEIGHT=2160
    ;;
  *)
    if [[ "$RESOLUTION" =~ ^([0-9]+)x([0-9]+)$ ]]; then
      WIDTH="${BASH_REMATCH[1]}"
      HEIGHT="${BASH_REMATCH[2]}"
      (( WIDTH >= 640 && HEIGHT >= 480 )) || err "Resolution must be at least 640x480."
    else
      err "Unsupported resolution '$RESOLUTION'. Use 'hd', '4k', or WIDTHxHEIGHT (e.g. 2560x1440)."
    fi
    ;;
esac

# Check Incus availability
command -v incus >/dev/null 2>&1 || err "'incus' CLI not found. Install Incus first."

if ! incus info >/dev/null 2>&1; then
  err "Cannot communicate with the Incus daemon. Ensure incus.service is running and your user is in the 'incus-admin' group (try 'newgrp incus-admin' or re-login)."
fi

# Check if container already exists
if incus info "$CONTAINER_NAME" >/dev/null 2>&1; then
  if [[ "$RECREATE" == true ]]; then
    log "Deleting existing container '$CONTAINER_NAME' (--recreate)..."
    incus delete -f "$CONTAINER_NAME"
  else
    err "Container '$CONTAINER_NAME' already exists. Pass --recreate to replace it or choose another --name."
  fi
fi

# Warn if host port is already bound
if command -v ss >/dev/null 2>&1; then
  if ss -tln | grep -qE ":${RDP_PORT}[[:space:]]"; then
    warn "Host TCP port ${RDP_PORT} appears to already be in use. Adding the proxy device may fail unless you pass a different --port."
  fi
fi

# Ask for the RDP password interactively unless RDP_PASSWORD is provided via env
if [[ -z "${RDP_PASSWORD:-}" ]]; then
  while true; do
    read -r -s -p "Enter RDP password for user '${USERNAME}': " RDP_PASSWORD
    printf '\n'
    if [[ -z "$RDP_PASSWORD" ]]; then
      warn "Password cannot be empty."
      continue
    fi
    read -r -s -p "Confirm RDP password: " RDP_PASSWORD_CONFIRM
    printf '\n'
    if [[ "$RDP_PASSWORD" != "$RDP_PASSWORD_CONFIRM" ]]; then
      warn "Passwords do not match. Please try again."
      continue
    fi
    unset RDP_PASSWORD_CONFIRM
    break
  done
fi

PASSWORD_FILE="/home/${USERNAME}/${PASSWORD_FILE_REL}"

# Write password to a restricted temp file on host so it never appears in process args
TMP_PASS_FILE="$(mktemp)"
chmod 600 "$TMP_PASS_FILE"
trap 'rm -f "$TMP_PASS_FILE"' EXIT
printf '%s\n' "$RDP_PASSWORD" > "$TMP_PASS_FILE"
unset RDP_PASSWORD

log "Launching Fedora ${FEDORA_VERSION} container '${CONTAINER_NAME}'..."
incus launch "images:fedora/${FEDORA_VERSION}" "$CONTAINER_NAME"

if [[ "$ATTACH_GPU" == true ]]; then
  if [[ -d /dev/dri ]]; then
    log "Attaching host GPU (/dev/dri) to container for KWin Wayland OpenGL/EGL compositing..."
    incus config device add "$CONTAINER_NAME" gpu gpu mode=0666
  else
    warn "Host /dev/dri not found; skipping GPU passthrough. KWin Wayland screencasting requires a DRM render node (e.g. a host GPU or the 'vgem' kernel module)."
  fi
fi

log "Waiting for container networking to come online..."
NET_READY=false
for _ in $(seq 1 30); do
  if incus exec "$CONTAINER_NAME" -- bash -c "ip -4 route show default | grep -q . && getent hosts fedoraproject.org >/dev/null 2>&1"; then
    NET_READY=true
    break
  fi
  sleep 2
done
[[ "$NET_READY" == true ]] || err "Container '${CONTAINER_NAME}' did not get internet/DNS connectivity. If using firewalld on Fedora, ensure 'incusbr0' is in the trusted zone."

log "Installing KDE Plasma Wayland, KRdp, PipeWire, and desktop essentials (this may take a few minutes)..."
incus exec "$CONTAINER_NAME" -- dnf install -y --setopt=install_weak_deps=False \
  plasma-desktop \
  plasma-workspace \
  kwin \
  krdp \
  xdg-desktop-portal-kde \
  pipewire \
  wireplumber \
  pipewire-pulseaudio \
  plasma-pa \
  xorg-x11-server-Xwayland \
  mesa-dri-drivers \
  mesa-libgbm \
  libglvnd-gles \
  libglvnd-egl \
  libglvnd-glx \
  plasma-systemsettings \
  kscreen \
  konsole \
  dolphin \
  kate \
  plasma-breeze \
  breeze-icon-theme \
  breeze-cursor-theme \
  kde-gtk-config \
  polkit-kde \
  plasma-lookandfeel-fedora \
  xdg-user-dirs \
  default-fonts-core-sans \
  default-fonts-core-mono \
  google-noto-sans-fonts \
  dbus-broker \
  sudo \
  openssl \
  passwd \
  procps-ng \
  which

log "Creating user '${USERNAME}' and preparing home directories..."
incus exec "$CONTAINER_NAME" -- env USERNAME="$USERNAME" bash -s <<'REMOTE_EOF'
set -euo pipefail
if ! id -u "$USERNAME" >/dev/null 2>&1; then
  useradd -m -G wheel "$USERNAME"
fi
mkdir -p "/home/${USERNAME}/.config/krdp" \
         "/home/${USERNAME}/.config/systemd/user/plasma-kwin_wayland.service.d" \
         "/home/${USERNAME}/.local/bin"
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config" "/home/${USERNAME}/.local"
REMOTE_EOF

log "Storing RDP password in container at '${PASSWORD_FILE}'..."
incus file push "$TMP_PASS_FILE" "${CONTAINER_NAME}${PASSWORD_FILE}" --mode=0600
rm -f "$TMP_PASS_FILE"

log "Configuring headless KDE Plasma Wayland and KRdp services..."
incus exec "$CONTAINER_NAME" -- env \
  CONTAINER_NAME="$CONTAINER_NAME" \
  USERNAME="$USERNAME" \
  PASSWORD_FILE="$PASSWORD_FILE" \
  WIDTH="$WIDTH" \
  HEIGHT="$HEIGHT" \
  SCALE="$SCALE" \
  bash -s <<'REMOTE_EOF'
set -euo pipefail

chown "${USERNAME}:${USERNAME}" "$PASSWORD_FILE"
chmod 600 "$PASSWORD_FILE"

# Also set the container user's Linux password to match so sudo/desktop auth works
RDP_PASS="$(tr -d '\r\n' < "$PASSWORD_FILE")"
printf '%s:%s\n' "$USERNAME" "$RDP_PASS" | chpasswd
unset RDP_PASS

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

# Disable screen locker, idle dimming/suspend, and KWallet first-run popups
cat <<'EOF' > "/home/${USERNAME}/.config/kscreenlockerrc"
[Daemon]
Autolock=false
LockOnResume=false
EOF

cat <<'EOF' > "/home/${USERNAME}/.config/kwalletrc"
[Wallet]
Enabled=false
First Use=false
EOF

cat <<'EOF' > "/home/${USERNAME}/.config/powerdevilrc"
[AC][Display]
DimDisplayWhenIdle=false
TurnOffDisplayWhenIdle=false

[AC][SuspendAndShutdown]
AutoSuspendAction=0
EOF

# Configure KWin Wayland to run with a virtual framebuffer at the requested resolution
cat <<EOF > "/home/${USERNAME}/.config/systemd/user/plasma-kwin_wayland.service.d/headless.conf"
[Service]
ExecStart=
ExecStart=/usr/bin/kwin_wayland_wrapper --xwayland --virtual --width ${WIDTH} --height ${HEIGHT} --scale ${SCALE} --no-lockscreen
EOF

# Systemd user service that starts the KDE Plasma Wayland session on container boot
cat <<'EOF' > "/home/${USERNAME}/.config/systemd/user/plasma-headless-session.service"
[Unit]
Description=Headless KDE Plasma Wayland Session
After=dbus.service pipewire.service wireplumber.service

[Service]
Type=simple
Environment=XDG_SESSION_TYPE=wayland
Environment=XDG_CURRENT_DESKTOP=KDE
Environment=KDE_SESSION_VERSION=6
Environment=DESKTOP_SESSION=plasma
Environment=QT_QPA_PLATFORM=wayland
ExecStart=/usr/bin/startplasma-wayland
Restart=on-failure
RestartSec=3

[Install]
WantedBy=default.target
EOF

# Wrapper that reads the RDP password from the text file and launches krdpserver
cat <<EOF > "/home/${USERNAME}/.local/bin/start-krdp.sh"
#!/usr/bin/env bash
set -euo pipefail

PASS_FILE='${PASSWORD_FILE}'
if [[ ! -r "\$PASS_FILE" ]]; then
  echo "RDP password file not readable: \$PASS_FILE" >&2
  exit 1
fi

RDP_PASS="\$(tr -d '\r\n' < "\$PASS_FILE")"

exec /usr/bin/krdpserver \\
  --desktopfile org.kde.krdpserver \\
  --plasma \\
  --mode SharedAccess \\
  --address 0.0.0.0 \\
  --port 3389 \\
  --certificate '/home/${USERNAME}/.config/krdp/tls.crt' \\
  --certificate-key '/home/${USERNAME}/.config/krdp/tls.key' \\
  --username '${USERNAME}' \\
  --password "\$RDP_PASS"
EOF
chmod 700 "/home/${USERNAME}/.local/bin/start-krdp.sh"

# Systemd user service for KRdp bound to the Plasma Wayland graphical session
cat <<EOF > "/home/${USERNAME}/.config/systemd/user/krdp-headless.service"
[Unit]
Description=KRdp Remote Desktop Server
After=plasma-workspace.target plasma-kwin_wayland.service pipewire.service wireplumber.service
PartOf=graphical-session.target

[Service]
Type=simple
ExecStart=/home/${USERNAME}/.local/bin/start-krdp.sh
Restart=on-failure
RestartSec=3

[Install]
WantedBy=plasma-workspace.target
EOF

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
systemctl --user -M "${USERNAME}@" enable plasma-headless-session.service
systemctl --user -M "${USERNAME}@" enable krdp-headless.service
systemctl --user -M "${USERNAME}@" start plasma-headless-session.service
REMOTE_EOF

log "Exposing RDP on host ${LISTEN_ADDRESS}:${RDP_PORT} via Incus proxy device..."
incus config device add "$CONTAINER_NAME" rdp proxy \
  "listen=tcp:${LISTEN_ADDRESS}:${RDP_PORT}" \
  "connect=tcp:127.0.0.1:3389"

log "Waiting for KRdp server to listen on port 3389 inside container..."
RDP_READY=false
for _ in $(seq 1 30); do
  if incus exec "$CONTAINER_NAME" -- bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1; then
    RDP_READY=true
    break
  fi
  sleep 1
done
[[ "$RDP_READY" == true ]] || warn "KRdp server is not listening on port 3389 yet. Check logs with: incus exec ${CONTAINER_NAME} -- journalctl --user -M ${USERNAME}@ -u krdp-headless.service"

cat <<EOF

====================================================================
Fedora KDE Plasma Wayland RDP container is ready!
====================================================================
  Container name : ${CONTAINER_NAME}
  Username       : ${USERNAME}
  Password file  : ${PASSWORD_FILE} (inside container, mode 0600)
  Resolution     : ${WIDTH}x${HEIGHT} (scale ${SCALE}) + dynamic RDP resize
  RDP endpoint   : ${LISTEN_ADDRESS}:${RDP_PORT}

Connect examples:
  # FreeRDP (with dynamic window resizing):
  xfreerdp /v:127.0.0.1:${RDP_PORT} /u:${USERNAME} /dynamic-resolution /cert:tofu

  # If your local FreeRDP build lacks an OpenH264 decoder, add /gfx:progressive:
  xfreerdp /v:127.0.0.1:${RDP_PORT} /u:${USERNAME} /dynamic-resolution /gfx:progressive /cert:tofu

  # Remmina / KRDC / Windows Remote Desktop:
  Connect to <host-ip>:${RDP_PORT} with username '${USERNAME}' and enable
  dynamic resolution in your client for automatic window resizing.

Notes:
  - To change the RDP password later, update '${PASSWORD_FILE}' inside the
    container and restart krdp-headless.service:
      incus exec ${CONTAINER_NAME} -- systemctl --user -M ${USERNAME}@ restart krdp-headless.service
  - If connecting from another machine on a Fedora host with firewalld, open
    port ${RDP_PORT}/tcp:
      sudo firewall-cmd --add-port=${RDP_PORT}/tcp --permanent && sudo firewall-cmd --reload
====================================================================
EOF
