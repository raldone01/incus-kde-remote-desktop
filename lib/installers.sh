#!/usr/bin/env bash
# shellcheck disable=SC2154
ensure_rpmfusion_free() {
  local ct="$1"
  if incus exec "$ct" -- rpm -q rpmfusion-free-release >/dev/null 2>&1; then
    return 0
  fi
  retry_cmd "Install RPM Fusion Free release" \
    incus exec "$ct" -- dnf install -y "https://mirrors.rpmfusion.org/free/fedora/rpmfusion-free-release-${FEDORA_VERSION}.noarch.rpm"
}

ensure_rpmfusion_nonfree() {
  local ct="$1"
  if incus exec "$ct" -- rpm -q rpmfusion-nonfree-release >/dev/null 2>&1; then
    return 0
  fi
  retry_cmd "Install RPM Fusion Nonfree release" \
    incus exec "$ct" -- dnf install -y "https://mirrors.rpmfusion.org/nonfree/fedora/rpmfusion-nonfree-release-${FEDORA_VERSION}.noarch.rpm"
}

install_vaapi_drivers() {
  local ct="$1"
  if [[ "$VAAPI_ENABLED" != true ]]; then
    log "No hardware VA-API video accelerator detected on attached host GPU(s); skipping VA-API driver setup."
    return 0
  fi

  log "Installing VA-API support inside container (accelerators: ${VAAPI_SUMMARY})..."
  retry_cmd "Install libva and libva-utils" \
    incus exec "$ct" -- dnf install -y libva libva-utils

  if [[ "$VAAPI_AMD" == true ]]; then
    ensure_rpmfusion_free "$ct"
    retry_cmd "Install mesa-va-drivers-freeworld" \
      incus exec "$ct" -- dnf install -y --allowerasing mesa-va-drivers-freeworld
  fi

  if [[ "$VAAPI_INTEL" == true ]]; then
    retry_cmd "Install libva-intel-media-driver" \
      incus exec "$ct" -- dnf install -y libva-intel-media-driver
    if ensure_rpmfusion_nonfree "$ct"; then
      retry_cmd "Install intel-media-driver" \
        incus exec "$ct" -- dnf install -y --allowerasing intel-media-driver || true
    fi
  fi

  if [[ "$VAAPI_NVIDIA" == true ]]; then
    retry_cmd "Install libva-nvidia-driver" \
      incus exec "$ct" -- dnf install -y libva-nvidia-driver
  fi
}

install_nonfree_ffmpeg() {
  local ct="$1"
  if [[ "$INSTALL_NONFREE_FFMPEG" != true ]]; then
    return 0
  fi

  log "Installing RPM Fusion full FFmpeg and non-free/patent-encumbered codecs & encoder/decoder tools inside container..."
  ensure_rpmfusion_free "$ct"
  ensure_rpmfusion_nonfree "$ct"

  retry_cmd "Swap ffmpeg-free for RPM Fusion full ffmpeg" \
    incus exec "$ct" -- dnf swap -y ffmpeg-free ffmpeg --allowerasing

  retry_cmd "Install multimedia encoders, decoders, and GStreamer codec plugins" \
    incus exec "$ct" -- dnf install -y --allowerasing \
    x264 \
    x265 \
    fdk-aac \
    lame \
    opus-tools \
    svt-av1 \
    gstreamer1-plugins-bad-freeworld \
    gstreamer1-plugins-ugly \
    gstreamer1-plugin-libav \
    gstreamer1-plugin-openh264 \
    mozilla-openh264
}

install_antigravity_app() {
  local ct="$1"
  if [[ "$INSTALL_ANTIGRAVITY" != true ]]; then
    return 0
  fi

  log "Installing Google Antigravity App (/opt/antigravity + desktop launcher) inside container..."
  retry_cmd "Install Antigravity runtime dependencies" \
    incus exec "$ct" -- dnf install -y \
    gtk3 \
    nss \
    alsa-lib \
    libXScrnSaver \
    libXtst \
    at-spi2-atk \
    cups-libs \
    mesa-libgbm \
    libnotify \
    xdg-utils \
    libsecret

  local install_script
  read -r -d '' install_script <<'REMOTE_EOF' || true
set -euo pipefail
arch="$(uname -m)"
case "$arch" in
  x86_64|amd64) arch_dir="linux-x64" ;;
  aarch64|arm64) arch_dir="linux-arm" ;;
  *)
    echo "Unsupported architecture for Google Antigravity App: ${arch}" >&2
    exit 1
    ;;
esac

tarball_url="$(
  curl -fsSL https://antigravity.google/docs/getting-started.md \
    | grep -oE "https://storage\.googleapis\.com/antigravity-public/antigravity-hub/[^)\"[:space:]]+/${arch_dir}/Antigravity\.tar\.gz" \
    | head -n 1
)"
if [[ -z "$tarball_url" ]]; then
  echo "Failed to discover Google Antigravity App (${arch_dir}) download URL from antigravity.google/docs/getting-started.md" >&2
  exit 1
fi

mkdir -p /opt
work="$(mktemp -d /opt/.antigravity.XXXXXX)"
app=/opt/antigravity
cleanup() {
  if [[ -d "$work/previous" && ! -e "$app" ]]; then
    mv -T "$work/previous" "$app" || return 1
  fi
  rm -rf "$work"
}
trap cleanup EXIT
curl -fsSL "$tarball_url" -o "$work/app.tar.gz"
mkdir "$work/new"
tar -xzf "$work/app.tar.gz" --strip-components=1 -C "$work/new"
[[ -s "$work/new/antigravity" && -s "$work/new/resources/app.asar" ]] || {
  echo "Incomplete Antigravity archive" >&2
  exit 1
}
chmod 755 "$work/new" "$work/new/antigravity"
if [[ -f "$work/new/chrome-sandbox" ]]; then
  chown root:root "$work/new/chrome-sandbox"
  chmod 4755 "$work/new/chrome-sandbox"
fi

if [[ -d "$app" ]]; then
  mv -T "$app" "$work/previous"
fi
mv -T "$work/new" "$app"
ln -sf /opt/antigravity/antigravity /usr/local/bin/antigravity

icon_name=""
if [[ -f /opt/antigravity/resources/app.asar ]] && command -v python3 >/dev/null 2>&1; then
  icon_dim="$(
    python3 - /opt/antigravity/resources/app.asar /usr/share/pixmaps/antigravity.png <<'PYEOF' || true
import json, os, struct, sys

asar_path, out_png = sys.argv[1], sys.argv[2]
with open(asar_path, "rb") as f:
    header_size = struct.unpack("<I", f.read(8)[4:8])[0]
    f.seek(12)
    str_len = struct.unpack("<I", f.read(4))[0]
    header = json.loads(f.read(str_len).decode("utf-8"))
    data_offset = 8 + header_size
    entry = header.get("files", {}).get("icon.png")
    if not entry or "offset" not in entry or "size" not in entry:
        sys.exit(1)
    f.seek(data_offset + int(entry["offset"]))
    png = f.read(int(entry["size"]))

if not png.startswith(b"\x89PNG\r\n\x1a\n") or len(png) < 24:
    sys.exit(1)

w, h = struct.unpack(">II", png[16:24])
os.makedirs(os.path.dirname(out_png), exist_ok=True)
with open(out_png, "wb") as out:
    out.write(png)
print(f"{w}x{h}")
PYEOF
  )"
  if [[ -n "$icon_dim" && -s /usr/share/pixmaps/antigravity.png ]]; then
    chmod 644 /usr/share/pixmaps/antigravity.png
    mkdir -p "/usr/share/icons/hicolor/${icon_dim}/apps"
    cp /usr/share/pixmaps/antigravity.png "/usr/share/icons/hicolor/${icon_dim}/apps/antigravity.png"
    chmod 644 "/usr/share/icons/hicolor/${icon_dim}/apps/antigravity.png"
    icon_name="antigravity"
  fi
fi

if [[ -z "$icon_name" ]]; then
  icon_name="$(find /opt/antigravity/resources -maxdepth 4 -type f \( -iname '*icon*.png' -o -iname '*antigravity*.png' -o -iname '*icon*.svg' \) 2>/dev/null | head -n 1 || true)"
  icon_name="${icon_name:-applications-development}"
fi

cat <<EOF > /usr/share/applications/antigravity.desktop
[Desktop Entry]
Name=Google Antigravity
Comment=AI-first development platform by Google
GenericName=AI Development Platform
Exec=/usr/local/bin/antigravity %U
Icon=${icon_name}
Type=Application
StartupNotify=true
StartupWMClass=Antigravity
Categories=Development;IDE;
Terminal=false
EOF
gtk-update-icon-cache -f /usr/share/icons/hicolor >/dev/null 2>&1 || true
update-desktop-database /usr/share/applications >/dev/null 2>&1 || true
REMOTE_EOF

  retry_cmd "Download and install Google Antigravity App" \
    incus exec "$ct" -- bash -c "$install_script"
}

install_antigravity_cli() {
  local ct="$1" user="$2"
  if [[ "$INSTALL_ANTIGRAVITY" != true ]]; then
    return 0
  fi

  log "Installing Google Antigravity CLI (agy) for '${user}'..."
  # shellcheck disable=SC2016
  local cli_script='set -euo pipefail; tmp="$(mktemp)"; trap '\''rm -f "$tmp"'\'' EXIT; curl -fsSL https://antigravity.google/cli/install.sh -o "$tmp"; bash "$tmp"'
  retry_cmd "Install Google Antigravity CLI (agy)" \
    incus exec "$ct" -- su - "$user" -c "$cli_script"
}

install_nvm() {
  local ct="$1" user="$2"
  if [[ "$INSTALL_DEV_TOOLS" != true ]]; then
    return 0
  fi

  log "Installing nvm and default Node.js LTS (with npm) for '${user}'..."
  local nvm_script
  nvm_script="$(
    cat <<'NVM_EOF'
set -euo pipefail
export NVM_DIR="$HOME/.nvm"
# Drain the tag list so git does not receive SIGPIPE under pipefail.
NVM_TAG="$(git ls-remote --refs --tags --sort=-v:refname https://github.com/nvm-sh/nvm.git 'v*' | awk -F/ 'NR == 1 {print $NF}')"
if [[ -z "$NVM_TAG" ]]; then
  echo "ERROR: Failed to discover latest nvm release tag from GitHub." >&2
  exit 1
fi
rm -rf "$NVM_DIR"
git clone --depth 1 --branch "$NVM_TAG" https://github.com/nvm-sh/nvm.git "$NVM_DIR"
# nvm.sh is not nounset/errexit-clean; relax shell options while sourcing and running nvm
set +euo pipefail
# shellcheck source=/dev/null
. "$NVM_DIR/nvm.sh"
nvm install --lts && nvm alias default 'lts/*' && nvm use default
nvm_rc=$?
NODE_BIN="$(command -v node || true)"
NPM_BIN="$(command -v npm || true)"
set -euo pipefail
if ((nvm_rc != 0)); then
  echo "ERROR: nvm failed to install/activate Node.js LTS (rc=${nvm_rc})." >&2
  exit "$nvm_rc"
fi
if [[ -z "$NODE_BIN" || "$NODE_BIN" != "$NVM_DIR/"* || -z "$NPM_BIN" ]]; then
  echo "ERROR: nvm did not activate Node.js/npm under ${NVM_DIR} (node='${NODE_BIN}', npm='${NPM_BIN}')." >&2
  exit 1
fi
ln -sfn "$(dirname "$NODE_BIN")" "$NVM_DIR/current-bin"
NVM_EOF
  )"
  retry_cmd "Install nvm and Node.js LTS" \
    incus exec "$ct" -- su - "$user" -c "$nvm_script"
}

install_extras() {
  if incus exec "$CONTAINER_NAME" -- bash -c 'command -v flatpak >/dev/null 2>&1'; then
    log "Adding Flathub Flatpak remote..."
    retry_cmd "Add Flathub Flatpak remote" \
      incus exec "$CONTAINER_NAME" -- flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  fi

  if [[ "$NVIDIA_ENABLED" == true ]]; then
    log "Installing NVIDIA EGL external platforms (egl-gbm, egl-wayland, egl-wayland2) and linking nvidia-drm GBM backend..."
    retry_cmd "Install NVIDIA EGL external platforms" \
      incus exec "$CONTAINER_NAME" -- dnf install -y egl-gbm egl-wayland egl-wayland2
    incus exec "$CONTAINER_NAME" -- bash -s <<'REMOTE_EOF'
set -euo pipefail
ldconfig
mkdir -p /usr/lib64/gbm
# Link against the unversioned SONAME (libnvidia-allocator.so.1) so host NVIDIA driver upgrades continue working
ALLOC_LIB="$(find /usr/lib64 /usr/lib -maxdepth 2 -name 'libnvidia-allocator.so.1' 2>/dev/null | head -n 1 || true)"
if [[ -z "$ALLOC_LIB" ]]; then
  ALLOC_LIB="$(ldconfig -p | awk '/libnvidia-allocator\.so\.1 / {print $NF; exit}')"
fi
if [[ -n "$ALLOC_LIB" ]]; then
  ln -sf "$ALLOC_LIB" /usr/lib64/gbm/nvidia-drm_gbm.so
else
  echo "WARNING: libnvidia-allocator.so.1 not found inside container; skipping nvidia-drm_gbm.so symlink." >&2
fi
REMOTE_EOF
  fi

  install_vaapi_drivers "$CONTAINER_NAME"
  install_nonfree_ffmpeg "$CONTAINER_NAME"
  install_antigravity_app "$CONTAINER_NAME"

  if [[ "$INSTALL_CUDA" == true ]]; then
    log "Installing NVIDIA CUDA toolkit inside container (selecting newest Fedora CUDA repo with cuda-toolkit)..."
    incus exec "$CONTAINER_NAME" -- env \
      FEDORA_VERSION="$FEDORA_VERSION" \
      DOWNLOAD_RETRIES="$DOWNLOAD_RETRIES" \
      DOWNLOAD_RETRY_DELAY="$DOWNLOAD_RETRY_DELAY" \
      bash -s <<'REMOTE_EOF'
set -euo pipefail

ARCH="$(uname -m)"
SELECTED_REPO_VER=""
for ver in $(seq "$FEDORA_VERSION" -1 40); do
  REPO_URL="https://developer.download.nvidia.com/compute/cuda/repos/fedora${ver}/${ARCH}/cuda-fedora${ver}.repo"
  if curl -fsI --retry 3 --retry-delay 2 --connect-timeout 15 "$REPO_URL" >/dev/null 2>&1; then
    curl -fsSL --retry "$DOWNLOAD_RETRIES" --retry-delay "$DOWNLOAD_RETRY_DELAY" --connect-timeout 15 "$REPO_URL" -o /etc/yum.repos.d/cuda-fedora.repo
    if dnf --disablerepo='*' --enablerepo="cuda-fedora${ver}-${ARCH}" list --available cuda-toolkit >/dev/null 2>&1; then
      SELECTED_REPO_VER="$ver"
      break
    fi
    rm -f /etc/yum.repos.d/cuda-fedora.repo
  fi
done

if [[ -z "$SELECTED_REPO_VER" ]]; then
  echo "ERROR: Could not find an NVIDIA Fedora CUDA repository containing cuda-toolkit." >&2
  exit 1
fi

echo "Using NVIDIA CUDA repository: fedora${SELECTED_REPO_VER}/${ARCH}"
REMOTE_EOF

    # Install cuda-toolkit (NOT the 'cuda' metapackage) so container CUDA libraries/nvcc do not
    # install host kernel nvidia-driver RPMs that conflict with Incus nvidia.runtime=true.
    retry_cmd "Install NVIDIA CUDA toolkit" \
      incus exec "$CONTAINER_NAME" -- dnf install -y gcc-c++ make cuda-toolkit

    incus exec "$CONTAINER_NAME" -- bash -s <<'REMOTE_EOF'
set -euo pipefail
cat <<'EOF' > /etc/profile.d/cuda.sh
export CUDA_HOME=/usr/local/cuda
case ":$PATH:" in
  *":/usr/local/cuda/bin:"*) ;;
  *) export PATH="/usr/local/cuda/bin:$PATH" ;;
esac
EOF
chmod 644 /etc/profile.d/cuda.sh

cat <<'EOF' > /etc/ld.so.conf.d/cuda.conf
/usr/local/cuda/lib64
EOF
ldconfig
REMOTE_EOF
  fi

  # Install nvtop alongside NVIDIA CUDA/compute tools.
  if [[ "$INSTALL_CUDA" == true ]]; then
    log "Installing nvtop for NVIDIA GPU monitoring..."
    retry_cmd "Install nvtop" \
      incus exec "$CONTAINER_NAME" -- dnf install -y nvtop
  fi

  # Install NVIDIA Container Toolkit inside the container so nested Docker can use --gpus all
  # whenever Docker and NVIDIA support tools (--cuda / auto on NVIDIA passthrough) are enabled.
  if [[ "$INSTALL_DOCKER" == true && "$INSTALL_CUDA" == true ]]; then
    log "Installing NVIDIA Container Toolkit for nested Docker GPU passthrough..."
    retry_cmd "Download NVIDIA Container Toolkit repo" \
      incus exec "$CONTAINER_NAME" -- curl -fsSL --connect-timeout 15 \
      https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo \
      -o /etc/yum.repos.d/nvidia-container-toolkit.repo
    retry_cmd "Install NVIDIA Container Toolkit" \
      incus exec "$CONTAINER_NAME" -- dnf install -y nvidia-container-toolkit
    incus exec "$CONTAINER_NAME" -- bash -s <<'REMOTE_EOF'
set -euo pipefail

nvidia-ctk runtime configure --runtime=docker

# Unprivileged nested containers cannot modify device cgroups inside Docker
if [[ -f /etc/nvidia-container-runtime/config.toml ]]; then
  sed -i 's/^[#[:space:]]*no-cgroups[[:space:]]*=.*/no-cgroups = true/' /etc/nvidia-container-runtime/config.toml
  grep -q '^no-cgroups = true' /etc/nvidia-container-runtime/config.toml || \
    sed -i '/^\[nvidia-container-cli\]/a no-cgroups = true' /etc/nvidia-container-runtime/config.toml
fi
ldconfig
REMOTE_EOF
  fi

  configure_container_timezone "$CONTAINER_NAME"
}
