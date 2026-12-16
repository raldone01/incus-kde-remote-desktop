#!/usr/bin/env bash

# Setup a Fedora Incus container running a headless KDE Plasma Wayland session
# exposed over RDP (container port 3389) via KRdp (XDG Desktop Portal mode)
# and key-only OpenSSH (container port 22), with optional host port proxying,
# dynamic window resizing, isolated Docker, Vulkan/EGL/VA-API GPU passthrough,
# optional NVIDIA GPU + CUDA support, dev/build tools, VS Code, and a removable
# workaround switch for https://github.com/lxc/incus/issues/4543.

SETUP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONTAINER_NAME="${CONTAINER_NAME:-fedora-kde-rdp}"
USERNAME="${USERNAME:-kdeuser}"
RESOLUTION="${RESOLUTION:-hd}"
SCALE="${SCALE:-1}"
PROXY_RDP_HOST_PORT="${PROXY_RDP_HOST_PORT:-}"
PROXY_SSH_HOST_PORT="${PROXY_SSH_HOST_PORT:-}"
LISTEN_ADDRESS="${LISTEN_ADDRESS:-0.0.0.0}"
FEDORA_VERSION="${FEDORA_VERSION:-45}"
INSTALL_DOCKER="${INSTALL_DOCKER:-true}"
INSTALL_CUDA="${INSTALL_CUDA:-auto}"
INSTALL_DEV_TOOLS="${INSTALL_DEV_TOOLS:-true}"
INSTALL_VSCODE="${INSTALL_VSCODE:-true}"
INSTALL_ANTIGRAVITY="${INSTALL_ANTIGRAVITY:-false}"
INSTALL_BROWSERS="${INSTALL_BROWSERS:-false}"
INSTALL_NONFREE_FFMPEG="${INSTALL_NONFREE_FFMPEG:-false}"
GPU_SPEC="${GPU_SPEC:-all}"
VAAPI_SPEC="${VAAPI_SPEC:-auto}"
CPU_LIMIT="${CPU_LIMIT:-}"
MEMORY_LIMIT="${MEMORY_LIMIT:-}"
MEMLOCK_LIMIT="${MEMLOCK_LIMIT:-}"
RESOLVED_MEMLOCK_LIMIT=""
STORAGE_LIMIT="${STORAGE_LIMIT:-}"
EGRESS_ONLY="${EGRESS_ONLY:-false}"
EGRESS_ONLY_ACL_NAME="${EGRESS_ONLY_ACL_NAME:-egress-public-only}"
RPM_CACHE="${RPM_CACHE:-false}"
RPM_CACHE_DIR="${RPM_CACHE_DIR:-}"
RESOLVED_RPM_CACHE_DIR=""
RPM_CACHE_ATTACHED=false
HOST_TIMEZONE="${HOST_TIMEZONE:-true}"
RESOLVED_HOST_TIMEZONE=""
DOWNLOAD_RETRIES="${DOWNLOAD_RETRIES:-5}"
DOWNLOAD_RETRY_DELAY="${DOWNLOAD_RETRY_DELAY:-5}"
GPU_SPECS=()
RESOLVED_GPU_DEVICES=()
ATTACHED_GPU_VENDORS=()
ATTACHED_ALL_GPUS=false
NVIDIA_ENABLED=false
AUTHORIZED_KEY_INPUTS=()
RESOLVED_AUTHORIZED_KEYS=()
# >>> BEGIN WORKAROUND: lxc/incus#4543 (https://github.com/lxc/incus/issues/4543)
WORKAROUND_INCUS_4543="${WORKAROUND_INCUS_4543:-auto}"
WORKAROUND_INCUS_4543_EFFECTIVE=false
WORKAROUND_INCUS_4543_AUTO_VER=""
WORKAROUND_INCUS_4543_APPLIED=false
# <<< END WORKAROUND: lxc/incus#4543
# >>> BEGIN WORKAROUND: kpipewire-vulkan (https://github.com/raldone01/kpipewire/tree/vulkan-video-encoding-upstream)
WORKAROUND_KPIPEWIRE_VULKAN="${WORKAROUND_KPIPEWIRE_VULKAN:-auto}"
KPIPEWIRE_VULKAN_REPO="${KPIPEWIRE_VULKAN_REPO:-https://github.com/raldone01/kpipewire.git}"
KPIPEWIRE_VULKAN_BRANCH="${KPIPEWIRE_VULKAN_BRANCH:-vulkan-video-encoding-upstream}"
KPIPEWIRE_VULKAN_PATH="${KPIPEWIRE_VULKAN_PATH:-}"
KPIPEWIRE_VULKAN_FFMPEG_REPO="${KPIPEWIRE_VULKAN_FFMPEG_REPO:-https://code.ffmpeg.org/FFmpeg/FFmpeg.git}"
KPIPEWIRE_VULKAN_FFMPEG_PREFIX="/usr/local/ffmpeg-git"
KPIPEWIRE_VULKAN_REPO_EXPLICIT=false
RESOLVED_KPIPEWIRE_SOURCE_MODE=""
RESOLVED_KPIPEWIRE_LOCAL_DIR=""
RESOLVED_KPIPEWIRE_GIT_REPO=""
RESOLVED_KPIPEWIRE_GIT_BRANCH=""
RESOLVED_KPIPEWIRE_GIT_SUBDIR=""
# <<< END WORKAROUND: kpipewire-vulkan
RECREATE=false
PRINT_COMMAND=false

usage() {
  local prog
  prog="$(basename "${BASH_SOURCE[0]}")"
  cat <<EOF
Usage: ${prog} [options]

Create and configure a Fedora Incus container running a KDE Plasma Wayland
desktop over RDP (KRdp on container port 3389) and key-only SSH (sshd on
container port 22), with optional host port proxies, dynamic window resizing,
isolated Docker, Vulkan/EGL/VA-API GPU passthrough, and NVIDIA GPU + CUDA support.

Maintenance (run separately):
  $0 --update-antigravity CONTAINER [USERNAME]   Refresh the app and CLI in a running container

Options:
  -n, --name <name>               Incus container name (default: ${CONTAINER_NAME})
  -u, --user <username>           Linux & RDP username inside container (default: ${USERNAME})
  -k, --authorized-key <key|file> Add SSH public key (literal key string or path to .pub /
                                  authorized_keys file) to ~/.ssh/authorized_keys (repeatable)
  -r, --resolution <preset>       Initial display resolution: hd (1920x1080),
                                  4k (3840x2160), or WIDTHxHEIGHT (default: ${RESOLUTION})
  -s, --scale <factor>            Wayland display scale factor (default: ${SCALE})
      --proxy-rdp-host-port <p>   Optional host TCP port to proxy to container RDP (port 3389)
      --proxy-ssh-host-port <p>   Optional host TCP port to proxy to container SSH (port 22)
  -l, --listen-address <addr>     Host bind address for optional host proxies (default: ${LISTEN_ADDRESS})
      --cpu <limit>               Incus CPU limit (e.g. 4, 0-3, 0,2-3; default: unlimited)
      --memory <limit>            Incus memory limit (e.g. 8GiB, 4096MiB, 50%; default: unlimited)
      --memlock <limit>           Incus kernel memlock limit (limits.kernel.memlock): bytes
                                  (e.g. 214748364800), size with unit (e.g. 200GiB), unlimited,
                                  or soft:hard (default: container default)
      --storage <size>            Incus root disk size quota (e.g. 40GiB, 100GB; default: unlimited)
      --egress-only / --no-egress-only
                                  Attach / skip a host-enforced Incus Network ACL blocking egress to
                                  private/non-public IPv4 & IPv6 ranges (default: --no-egress-only)
      --gpu <spec>                GPU passthrough specification (repeatable; default: all):
                                    all            Pass through all physical host GPUs
                                    nvidia         Pass through all NVIDIA GPUs (enables nvidia.runtime)
                                    nvidia:<sel>   Pass through a specific NVIDIA GPU by index (0, 1, ...),
                                                   PCI address (0000:01:00.0 / 01:00.0), or UUID (GPU-...)
                                    pci:<addr>     Pass through GPU at PCI address (e.g. pci:0000:00:04.0)
                                    id:<N>         Pass through DRM card ID (e.g. id:0, id:1)
                                    none           Disable GPU passthrough
      --no-gpu                    Alias for --gpu none
      --vaapi <spec>              VA-API hardware video acceleration setup (default: auto):
                                    auto              Install VA-API drivers for detected host accelerators
                                    /dev/dri/renderD* Also pass through a specific host render node for VA-API
                                    none              Disable VA-API driver setup
      --no-vaapi                  Alias for --vaapi none
      --docker / --no-docker      Install / skip isolated Docker inside the container (default: --docker)
      --cuda / --no-cuda          Install / skip NVIDIA support tools (CUDA toolkit, nvtop, and
                                  nvidia-container-toolkit when Docker is enabled; default: auto —
                                  enabled when an NVIDIA GPU is passed through)
      --dev-tools / --no-dev-tools
                                  Install / skip dev & build tools (ssh-agent, git, fastfetch, htop,
                                  Rust, Node.js/npm/nvm, uv, conda/mamba, C/C++ build tools;
                                  default: --dev-tools)
      --vscode / --no-vscode      Install / skip Visual Studio Code inside the container (default: --vscode)
      --antigravity / --no-antigravity
                                  Install / skip Google Antigravity App (/opt/antigravity + desktop
                                  launcher) and CLI (agy) (default: --no-antigravity)
      --browsers / --no-browsers  Install / skip web browsers (Chromium, Firefox, and Google Chrome
                                  on x86_64) (default: --no-browsers)
      --nonfree-ffmpeg / --no-nonfree-ffmpeg
                                  Install / skip RPM Fusion full FFmpeg (replacing ffmpeg-free) and
                                  non-free/patent-encumbered codecs & encoder/decoder tools (x264,
                                  x265, fdk-aac, lame, opus-tools, svt-av1, GStreamer plugins)
                                  (default: --no-nonfree-ffmpeg)
      --workaround-incus-4543 / --no-workaround-incus-4543
                                  Force-enable / disable lxc/incus#4543 workaround (default: auto —
                                  enabled for NVIDIA containers on Incus >= 7.7.0 and < 7.8)
      --workaround-kpipewire-vulkan / --no-workaround-kpipewire-vulkan
                                  Build local FFmpeg from git (${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}) and
                                  kpipewire (default branch: ${KPIPEWIRE_VULKAN_BRANCH}) linked against it
                                  into /usr/local/lib64 for Vulkan Video hardware encoding (default: auto —
                                  enabled when a hardware Vulkan GPU is passed through)
      --kpipewire-vulkan-repo <url|dir>
                                  Enable --workaround-kpipewire-vulkan using a custom kpipewire git
                                  repository URL or local host directory (default: ${KPIPEWIRE_VULKAN_REPO})
      --kpipewire-vulkan-branch <name>
                                  Enable --workaround-kpipewire-vulkan using a custom kpipewire git
                                  branch (default: ${KPIPEWIRE_VULKAN_BRANCH})
      --kpipewire-vulkan-path <dir|sub>
                                  Enable --workaround-kpipewire-vulkan using a local host kpipewire
                                  directory path or a relative subdirectory inside --kpipewire-vulkan-repo
      --fedora-version <ver>      Fedora image version from images: remote (default: ${FEDORA_VERSION})
      --host-timezone / --no-host-timezone
                                  Pass / skip passing the host timezone to the container
                                  (default: --host-timezone)
      --rpm-cache / --no-rpm-cache
                                  Enable / disable local host Fedora RPM & DNF5 cache
                                  (<repo>/.rpm-cache/fedora-<ver>) (default: --no-rpm-cache)
      --rpm-cache-dir <dir>       Enable --rpm-cache using a custom host cache directory
      --recreate / --no-recreate  Delete / keep existing container with the same name (default: --no-recreate)
      --print-command             Print the full command with all effective options explicitly written
                                  out as overrides and exit without modifying anything
  -h, --help                      Show this help message

Environment variables:
  CONTAINER_NAME, USERNAME, RESOLUTION, SCALE, PROXY_RDP_HOST_PORT,
  PROXY_SSH_HOST_PORT, LISTEN_ADDRESS, FEDORA_VERSION, GPU_SPEC, VAAPI_SPEC,
  CPU_LIMIT, MEMORY_LIMIT, MEMLOCK_LIMIT, STORAGE_LIMIT, EGRESS_ONLY,
  EGRESS_ONLY_ACL_NAME, HOST_TIMEZONE, RPM_CACHE, RPM_CACHE_DIR, DOWNLOAD_RETRIES,
  DOWNLOAD_RETRY_DELAY, INSTALL_DOCKER, INSTALL_CUDA, INSTALL_DEV_TOOLS,
  INSTALL_VSCODE, INSTALL_ANTIGRAVITY, INSTALL_BROWSERS, INSTALL_NONFREE_FFMPEG,
  WORKAROUND_INCUS_4543, WORKAROUND_KPIPEWIRE_VULKAN, KPIPEWIRE_VULKAN_REPO,
  KPIPEWIRE_VULKAN_BRANCH, KPIPEWIRE_VULKAN_PATH, KPIPEWIRE_VULKAN_FFMPEG_REPO,
  SSH_AUTHORIZED_KEYS (newline-separated keys/paths),
  USER_PASSWORD (if unset, prompts interactively).

Examples:
  ${prog} -n work-kde -u alice -k ~/.ssh/id_ed25519.pub --proxy-rdp-host-port 3389 --proxy-ssh-host-port 2222
  ${prog} -n design-4k -u bob -r 4k -s 1.5 -k ~/.ssh/id_ed25519.pub -k ~/.ssh/work.pub
  ${prog} -n ml-box -u dev -r 4k --gpu nvidia:0
  ${prog} -n dual-gpu -u dev --gpu pci:0000:00:04.0 --gpu nvidia:0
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

retry_cmd() {
  local desc="$1"
  shift
  local attempt=1 max_attempts="$DOWNLOAD_RETRIES" delay="$DOWNLOAD_RETRY_DELAY" rc=0
  while true; do
    rc=0
    "$@" || rc=$?
    if ((rc == 0)); then
      return 0
    fi
    if ((attempt >= max_attempts)); then
      warn "${desc} failed after ${max_attempts} attempt(s) (exit ${rc})."
      return "$rc"
    fi
    warn "${desc} failed (attempt ${attempt}/${max_attempts}, exit ${rc}); retrying in ${delay}s..."
    if ((delay > 0)); then
      sleep "$delay"
    fi
    attempt=$((attempt + 1))
    delay=$((delay * 2))
    if ((delay > 60)); then
      delay=60
    fi
  done
}

normalize_pci_addr() {
  local raw="${1,,}"
  # nvidia-smi prints 8-digit domains (00000000:01:00.0) -> normalize to 0000:01:00.0
  if [[ "$raw" =~ ^0000([0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f])$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  elif [[ "$raw" =~ ^([0-9a-f]{4}:[0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f])$ ]]; then
    printf '%s\n' "${BASH_REMATCH[1]}"
  elif [[ "$raw" =~ ^([0-9a-f]{2}:[0-9a-f]{2}\.[0-9a-f])$ ]]; then
    printf '0000:%s\n' "${BASH_REMATCH[1]}"
  else
    return 1
  fi
}

read_vendor_id() {
  local vendor_file="$1"
  [[ -r "$vendor_file" ]] || return 1
  tr '[:upper:]' '[:lower:]' <"$vendor_file"
}

is_nvidia_vendor_file() {
  [[ "$(read_vendor_id "$1" 2>/dev/null || true)" == "0x10de" ]]
}

list_host_nvidia_pcis() {
  local dev
  for dev in /sys/bus/pci/devices/*; do
    [[ -r "${dev}/class" ]] || continue
    if is_nvidia_vendor_file "${dev}/vendor" && [[ "$(tr '[:upper:]' '[:lower:]' <"${dev}/class")" == 0x03* ]]; then
      basename "$dev"
    fi
  done
}

host_has_nvidia_gpu() {
  [[ -e /dev/nvidiactl ]] || [[ -n "$(list_host_nvidia_pcis)" ]]
}

query_nvidia_smi_pci() {
  local field="$1" want="$2" key bus_id
  command -v nvidia-smi >/dev/null 2>&1 || return 1
  while IFS=, read -r key bus_id; do
    key="${key// /}"
    bus_id="${bus_id// /}"
    if [[ "$key" == "$want" ]]; then
      normalize_pci_addr "$bus_id"
      return $?
    fi
  done < <(nvidia-smi --query-gpu="${field},pci.bus_id" --format=csv,noheader)
  return 1
}

resolve_nvidia_pci() {
  local sel="$1" pci=""

  if pci="$(normalize_pci_addr "$sel" 2>/dev/null)"; then
    printf '%s\n' "$pci"
    return 0
  fi

  if [[ "$sel" == GPU-* || "$sel" == MIG-* ]]; then
    pci="$(query_nvidia_smi_pci uuid "$sel")" ||
      err "NVIDIA GPU UUID '${sel}' not found via nvidia-smi."
    printf '%s\n' "$pci"
    return 0
  fi

  if [[ "$sel" =~ ^[0-9]+$ ]]; then
    if pci="$(query_nvidia_smi_pci index "$sel")"; then
      printf '%s\n' "$pci"
      return 0
    fi
    local -a nv_pcis=()
    mapfile -t nv_pcis < <(list_host_nvidia_pcis)
    ((${#nv_pcis[@]} > sel)) ||
      err "NVIDIA GPU index '${sel}' not found on host (found ${#nv_pcis[@]} NVIDIA GPU(s))."
    printf '%s\n' "${nv_pcis[$sel]}"
    return 0
  fi

  err "Invalid NVIDIA GPU selector '${sel}'. Use an index (0, 1, ...), PCI address (0000:01:00.0), or UUID (GPU-...)."
}

add_gpu_device() {
  local args="$1" is_nv="${2:-false}" vendor="${3:-}"
  RESOLVED_GPU_DEVICES+=("$args")
  if [[ "$is_nv" == true ]]; then
    NVIDIA_ENABLED=true
  fi
  if [[ -n "$vendor" ]]; then
    ATTACHED_GPU_VENDORS+=("$vendor")
  fi
}

add_pci_gpu() {
  local raw="$1" force_nv="${2:-false}"
  local pci is_nv="$force_nv" vendor=""
  pci="$(normalize_pci_addr "$raw")" || err "Invalid PCI address '${raw}'."
  [[ -d "/sys/bus/pci/devices/${pci}" ]] || err "PCI GPU device '${pci}' not found on host."
  vendor="$(read_vendor_id "/sys/bus/pci/devices/${pci}/vendor" 2>/dev/null || true)"
  if [[ "$vendor" == "0x10de" ]]; then
    is_nv=true
  fi
  add_gpu_device "gputype=physical pci=${pci} mode=0666" "$is_nv" "$vendor"
}

add_drm_gpu() {
  local drm_id="$1" is_nv=false vendor=""
  [[ "$drm_id" =~ ^[0-9]+$ ]] || err "Invalid DRM card ID '${drm_id}'."
  vendor="$(read_vendor_id "/sys/class/drm/card${drm_id}/device/vendor" 2>/dev/null || true)"
  if [[ "$vendor" == "0x10de" ]]; then
    is_nv=true
  fi
  add_gpu_device "gputype=physical id=${drm_id} mode=0666" "$is_nv" "$vendor"
}

resolve_gpu_specs() {
  RESOLVED_GPU_DEVICES=()
  ATTACHED_GPU_VENDORS=()
  ATTACHED_ALL_GPUS=false
  NVIDIA_ENABLED=false

  local spec spec_lc nv_sel nv_pci
  for spec in "${GPU_SPECS[@]}"; do
    spec_lc="${spec,,}"
    case "$spec_lc" in
      none)
        RESOLVED_GPU_DEVICES=()
        ATTACHED_GPU_VENDORS=()
        ATTACHED_ALL_GPUS=false
        NVIDIA_ENABLED=false
        ;;
      all)
        if host_has_nvidia_gpu; then
          add_gpu_device "gputype=physical mode=0666" true "0x10de"
          ATTACHED_ALL_GPUS=true
        elif [[ -d /dev/dri ]]; then
          add_gpu_device "gputype=physical mode=0666" false
          ATTACHED_ALL_GPUS=true
        else
          warn "No host GPU (/dev/dri or NVIDIA) detected; skipping GPU passthrough."
        fi
        ;;
      nvidia)
        host_has_nvidia_gpu || err "No NVIDIA GPU detected on this host (--gpu nvidia)."
        add_gpu_device "gputype=physical vendorid=10de mode=0666" true "0x10de"
        ;;
      nvidia:*)
        nv_sel="${spec#*:}"
        [[ -n "$nv_sel" ]] || err "Missing NVIDIA GPU selector in '--gpu ${spec}'."
        nv_pci="$(resolve_nvidia_pci "$nv_sel")"
        add_pci_gpu "$nv_pci" true
        ;;
      pci:*)
        add_pci_gpu "${spec#*:}" false
        ;;
      id:*)
        add_drm_gpu "${spec#*:}"
        ;;
      card[0-9]*)
        add_drm_gpu "${spec_lc#card}"
        ;;
      *)
        if [[ "$spec" =~ ^[0-9]+$ ]]; then
          add_drm_gpu "$spec"
        elif normalize_pci_addr "$spec" >/dev/null 2>&1; then
          add_pci_gpu "$spec" false
        else
          err "Unsupported --gpu value '${spec}'. Use all, none, nvidia, nvidia:<idx|pci|uuid>, pci:<addr>, or id:<N>."
        fi
        ;;
    esac
  done
}

render_node_has_vaapi_codec() {
  local rn="$1"
  command -v vainfo >/dev/null 2>&1 || return 1
  grep -qE 'VAEntrypointEncSlice|VAEntrypointEncSliceLP|VAEntrypointVLD' \
    <<<"$(vainfo --display drm --device "$rn" 2>/dev/null || true)"
}

register_vaapi_vendor() {
  local vendor="$1" rn="${2:-}"
  case "$vendor" in
    0x1002) VAAPI_AMD=true ;;
    0x8086) VAAPI_INTEL=true ;;
    0x10de) VAAPI_NVIDIA=true ;;
    *)
      if [[ -n "$rn" ]] && render_node_has_vaapi_codec "$rn"; then
        VAAPI_OTHER=true
      fi
      ;;
  esac
}

resolve_vaapi_support() {
  VAAPI_ENABLED=false
  VAAPI_AMD=false
  VAAPI_INTEL=false
  VAAPI_NVIDIA=false
  VAAPI_OTHER=false
  VAAPI_EXTRA_NODES=()
  VAAPI_SUMMARY="none"

  case "${VAAPI_SPEC,,}" in
    none)
      VAAPI_SUMMARY="disabled"
      return 0
      ;;
    auto)
      if [[ "$ATTACHED_ALL_GPUS" == true ]]; then
        local rn vendor
        for rn in /dev/dri/renderD*; do
          [[ -c "$rn" ]] || continue
          vendor="$(read_vendor_id "/sys/class/drm/$(basename "$rn")/device/vendor" 2>/dev/null || true)"
          register_vaapi_vendor "$vendor" "$rn"
        done
      else
        local vendor
        for vendor in "${ATTACHED_GPU_VENDORS[@]}"; do
          register_vaapi_vendor "$vendor"
        done
      fi
      ;;
    /dev/dri/renderd*)
      [[ -c "$VAAPI_SPEC" ]] || err "VA-API render node '${VAAPI_SPEC}' not found on host."
      if [[ "$ATTACHED_ALL_GPUS" != true ]]; then
        VAAPI_EXTRA_NODES+=("$VAAPI_SPEC")
      fi
      local vendor
      vendor="$(read_vendor_id "/sys/class/drm/$(basename "$VAAPI_SPEC")/device/vendor" 2>/dev/null || true)"
      register_vaapi_vendor "$vendor" "$VAAPI_SPEC"
      # User explicitly requested this render node for VA-API even if vainfo isn't installed on host
      if [[ "$VAAPI_AMD" == false && "$VAAPI_INTEL" == false && "$VAAPI_NVIDIA" == false ]]; then
        VAAPI_OTHER=true
      fi
      ;;
    *)
      err "Unsupported --vaapi value '${VAAPI_SPEC}'. Use auto, none, or /dev/dri/renderD<N>."
      ;;
  esac

  local -a tags=()
  [[ "$VAAPI_AMD" == true ]] && tags+=("amd")
  [[ "$VAAPI_INTEL" == true ]] && tags+=("intel")
  [[ "$VAAPI_NVIDIA" == true ]] && tags+=("nvidia-decode")
  [[ "$VAAPI_OTHER" == true ]] && tags+=("generic")

  if [[ ${#tags[@]} -gt 0 ]]; then
    VAAPI_ENABLED=true
    VAAPI_SUMMARY="$(
      IFS=,
      printf '%s' "${tags[*]}"
    )"
  fi

  # If only NVIDIA (decode-only VA-API) is attached while the host also has an Intel/AMD
  # render node capable of h264_vaapi encoding, inform the user without altering their GPU selection.
  if [[ "$VAAPI_NVIDIA" == true && "$VAAPI_AMD" == false && "$VAAPI_INTEL" == false ]]; then
    local rn vendor
    for rn in /dev/dri/renderD*; do
      [[ -c "$rn" ]] || continue
      vendor="$(read_vendor_id "/sys/class/drm/$(basename "$rn")/device/vendor" 2>/dev/null || true)"
      if [[ "$vendor" == "0x1002" || "$vendor" == "0x8086" ]]; then
        log "Note: NVIDIA VA-API is decode-only; host also has an Intel/AMD VA-API encoder at ${rn} (use --gpu all or --vaapi ${rn} to expose it)."
        break
      fi
    done
  fi
}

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

install_browsers() {
  local ct="$1"
  if [[ "$INSTALL_BROWSERS" != true ]]; then
    return 0
  fi

  log "Installing web browsers (Chromium, Firefox, and Google Chrome) inside container..."
  retry_cmd "Install Chromium and Firefox" \
    incus exec "$ct" -- dnf install -y chromium firefox

  # Opt out of Fedora's default Chromium start page (fedoraproject.org/start)
  incus exec "$ct" -- bash -s <<'REMOTE_EOF'
set -euo pipefail
if [[ -f /etc/chromium/master_preferences ]]; then
  cat <<'EOF' > /etc/chromium/master_preferences
{
  "homepage_is_newtabpage": true,
  "distribution": {
    "alternate_shortcut_text": false,
    "oem_bubble": true,
    "chrome_shortcut_icon_index": 0,
    "create_all_shortcuts": true,
    "show_welcome_page": false,
    "system_level": false,
    "verbose_logging": false
  }
}
EOF
  chmod 644 /etc/chromium/master_preferences
fi
REMOTE_EOF

  local ct_arch
  ct_arch="$(incus exec "$ct" -- uname -m 2>/dev/null | tr -d '\r\n' || true)"
  if [[ "$ct_arch" == "x86_64" ]]; then
    retry_cmd "Import Google Chrome RPM GPG key" \
      incus exec "$ct" -- rpm --import https://dl.google.com/linux/linux_signing_key.pub
    incus exec "$ct" -- bash -s <<'REMOTE_EOF'
set -euo pipefail
cat <<'EOF' > /etc/yum.repos.d/google-chrome.repo
[google-chrome]
name=google-chrome
baseurl=https://dl.google.com/linux/chrome/rpm/stable/x86_64
enabled=1
gpgcheck=1
gpgkey=https://dl.google.com/linux/linux_signing_key.pub
EOF
REMOTE_EOF
    retry_cmd "Install Google Chrome" \
      incus exec "$ct" -- dnf install -y google-chrome-stable
  else
    warn "Google Chrome does not publish an official Linux RPM for architecture '${ct_arch:-unknown}'; installed Chromium and Firefox only."
  fi
}

prompt_password() {
  local label="$1" out_var="$2" pass confirm
  while true; do
    read -r -s -p "Enter ${label} for user '${USERNAME}': " pass
    printf '\n'
    if [[ -z "$pass" ]]; then
      warn "Password cannot be empty."
      continue
    fi
    read -r -s -p "Confirm ${label}: " confirm
    printf '\n'
    if [[ "$pass" != "$confirm" ]]; then
      warn "Passwords do not match. Please try again."
      continue
    fi
    printf -v "$out_var" '%s' "$pass"
    unset pass confirm
    return 0
  done
}

add_authorized_key_line() {
  local raw="$1" line existing
  line="${raw%$'\r'}"
  # Skip blank lines and comments
  [[ -z "${line//[[:space:]]/}" || "$line" =~ ^[[:space:]]*# ]] && return 0

  # Validate standard OpenSSH public key line (with optional leading key options)
  if ! [[ "$line" =~ (^|[[:space:]])(ssh-(ed25519|rsa|dss)|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com|sk-ecdsa-sha2-nistp256@openssh\.com)[[:space:]]+[A-Za-z0-9+/=]+ ]]; then
    err "Invalid SSH public key entry: '${line}'"
  fi

  for existing in "${RESOLVED_AUTHORIZED_KEYS[@]}"; do
    [[ "$existing" == "$line" ]] && return 0
  done
  RESOLVED_AUTHORIZED_KEYS+=("$line")
}

resolve_authorized_keys() {
  RESOLVED_AUTHORIZED_KEYS=()

  local -a inputs=()
  if [[ -n "${SSH_AUTHORIZED_KEYS:-}" ]]; then
    local env_line
    while IFS= read -r env_line; do
      [[ -z "${env_line//[[:space:]]/}" ]] && continue
      inputs+=("$env_line")
    done <<<"$SSH_AUTHORIZED_KEYS"
  fi
  if [[ ${#AUTHORIZED_KEY_INPUTS[@]} -gt 0 ]]; then
    inputs+=("${AUTHORIZED_KEY_INPUTS[@]}")
  fi

  local item file_line before_count
  for item in "${inputs[@]}"; do
    if [[ "$item" == \~/* ]]; then
      item="${HOME}/${item#\~/}"
    fi
    if [[ -f "$item" ]]; then
      [[ -r "$item" ]] || err "Authorized key file is not readable: '${item}'"
      before_count=${#RESOLVED_AUTHORIZED_KEYS[@]}
      while IFS= read -r file_line || [[ -n "$file_line" ]]; do
        add_authorized_key_line "$file_line"
      done <"$item"
      if ((${#RESOLVED_AUTHORIZED_KEYS[@]} == before_count)); then
        warn "No SSH public keys found in '${item}'."
      fi
    elif [[ "$item" != *" "* && ("$item" == */* || "$item" == *.pub || "$item" == "~"*) ]]; then
      err "Authorized key file not found: '${item}'"
    else
      add_authorized_key_line "$item"
    fi
  done
}

attach_host_file_if_exists() {
  local ct="$1" dev_name="$2" container_path="$3"
  shift 3
  local candidate
  for candidate in "$@"; do
    if [[ -f "$candidate" ]]; then
      log "Bind-mounting host '${candidate}' -> '${container_path}' (${dev_name})..."
      incus config device add "$ct" "$dev_name" disk \
        "source=${candidate}" \
        "path=${container_path}" \
        readonly=true
      return 0
    fi
  done
  warn "Host NVIDIA manifest not found for '${dev_name}' (checked: $*); skipping."
}

attach_nvidia_graphics_manifests() {
  local ct="$1"
  attach_host_file_if_exists "$ct" nvidia-vulkan-icd \
    /usr/share/vulkan/icd.d/nvidia_icd.json \
    /usr/share/vulkan/icd.d/nvidia_icd.json \
    /etc/vulkan/icd.d/nvidia_icd.json
  attach_host_file_if_exists "$ct" nvidia-vulkan-layers \
    /usr/share/vulkan/implicit_layer.d/nvidia_layers.json \
    /usr/share/vulkan/implicit_layer.d/nvidia_layers.json \
    /etc/vulkan/implicit_layer.d/nvidia_layers.json
  attach_host_file_if_exists "$ct" nvidia-egl-vendor \
    /usr/share/glvnd/egl_vendor.d/10_nvidia.json \
    /usr/share/glvnd/egl_vendor.d/10_nvidia.json \
    /etc/glvnd/egl_vendor.d/10_nvidia.json
}

# >>> BEGIN WORKAROUND: lxc/incus#4543 (https://github.com/lxc/incus/issues/4543)
# Remove these functions (along with WORKAROUND_INCUS_4543 option/flag/call site)
# once no supported host runs an affected Incus version (>= 7.7.0 and < 7.8).
get_host_incus_version() {
  command -v incus >/dev/null 2>&1 || return 1
  local out ver=""
  out="$(incus version 2>/dev/null || true)"
  ver="$(awk -F': *' '/^Server version:/ {print $2; exit}' <<<"$out")"
  if [[ -z "$ver" ]]; then
    ver="$(awk -F': *' '/^Client version:/ {print $2; exit}' <<<"$out")"
  fi
  if [[ -z "$ver" ]]; then
    ver="$(incus --version 2>/dev/null | head -n 1 || true)"
  fi
  [[ -n "$ver" ]] || return 1
  printf '%s\n' "$ver"
}

incus_version_affected_by_4543() {
  local raw="${1:-}"
  if [[ -z "$raw" ]]; then
    raw="$(get_host_incus_version)" || return 1
  fi
  local major minor
  if [[ "$raw" =~ ^([0-9]+)\.([0-9]+)(\.[0-9]+)? ]]; then
    major="${BASH_REMATCH[1]}"
    minor="${BASH_REMATCH[2]}"
  else
    return 1
  fi
  # Affected range: >= 7.7.0 and < 7.8 (i.e. 7.7 / 7.7.x)
  ((10#$major == 7 && 10#$minor == 7))
}

apply_incus_issue_4543_workaround() {
  local ct="$1"

  if [[ "$WORKAROUND_INCUS_4543" == false ]]; then
    return 0
  fi

  if [[ "$NVIDIA_ENABLED" != true ]]; then
    if [[ "$WORKAROUND_INCUS_4543" == true ]]; then
      log "Workaround lxc/incus#4543 skipped: nvidia.runtime is not enabled for this container."
    fi
    return 0
  fi

  local incus_ver=""
  if [[ "$WORKAROUND_INCUS_4543" == auto ]]; then
    incus_ver="${WORKAROUND_INCUS_4543_AUTO_VER:-$(get_host_incus_version 2>/dev/null || true)}"
    if [[ -z "$incus_ver" ]] || ! incus_version_affected_by_4543 "$incus_ver"; then
      return 0
    fi
    log "Detected Incus ${incus_ver} (>= 7.7.0 and < 7.8) with NVIDIA runtime; automatically applying workaround for https://github.com/lxc/incus/issues/4543 (pass --no-workaround-incus-4543 to opt out)."
  else
    log "Applying workaround for https://github.com/lxc/incus/issues/4543 (attaching dynamic unix-char devices for NVIDIA non-card nodes)..."
  fi

  # Attach non-card NVIDIA char devices via Incus unix-char (with non-colliding
  # container paths and required=false). On every container start (including after
  # host reboots when dynamic majors like nvidia-uvm change), Incus stat()s each
  # host node and dynamically generates the matching cgroup2 devices.allow rule,
  # while nvidia.runtime=true continues mounting the real /dev/nvidia* paths.
  local -A nv_nodes=(
    ["nvidiactl"]="/dev/nvidiactl"
    ["nvidia-uvm"]="/dev/nvidia-uvm"
    ["nvidia-uvm-tools"]="/dev/nvidia-uvm-tools"
    ["nvidia-modeset"]="/dev/nvidia-modeset"
    ["nvidia-cap1"]="/dev/nvidia-caps/nvidia-cap1"
    ["nvidia-cap2"]="/dev/nvidia-caps/nvidia-cap2"
  )

  # Also include any additional /dev/nvidia-caps/nvidia-cap* nodes currently on the host
  local cap_dev cap_name
  for cap_dev in /dev/nvidia-caps/nvidia-cap*; do
    [[ -c "$cap_dev" ]] || continue
    cap_name="$(basename "$cap_dev")"
    nv_nodes["$cap_name"]="$cap_dev"
  done

  if [[ ! -c /dev/nvidia-uvm ]] && command -v nvidia-modprobe >/dev/null 2>&1; then
    nvidia-modprobe -u -c=0 >/dev/null 2>&1 || true
  fi

  if [[ ! -c /dev/nvidia-uvm ]]; then
    warn "Workaround lxc/incus#4543: /dev/nvidia-uvm does not exist on the host yet. Load nvidia_uvm (e.g. 'sudo nvidia-modprobe -u -c=0') before starting CUDA workloads; consider running nvidia-modprobe on host boot before incus-startup.service."
  fi

  local key src dev_name
  while IFS= read -r key; do
    [[ -n "$key" ]] || continue
    src="${nv_nodes[$key]}"
    dev_name="incus-4543-${key}"
    incus config device add "$ct" "$dev_name" unix-char \
      "source=${src}" \
      "path=/dev/.${dev_name}" \
      mode=0666 \
      required=false
  done < <(printf '%s\n' "${!nv_nodes[@]}" | sort)
  WORKAROUND_INCUS_4543_APPLIED=true
}
# <<< END WORKAROUND: lxc/incus#4543

# >>> BEGIN WORKAROUND: kpipewire-vulkan (https://github.com/raldone01/kpipewire/tree/vulkan-video-encoding-upstream)
# Remove these functions (along with WORKAROUND_KPIPEWIRE_VULKAN defaults, CLI flags,
# help text, call sites, and summary line) once upstream Fedora FFmpeg and kpipewire
# ship Vulkan Video hardware encoding support.
expand_leading_tilde() {
  local p="$1"
  if [[ "$p" == "~" ]]; then
    printf '%s\n' "$HOME"
  elif [[ "$p" == \~/* ]]; then
    printf '%s\n' "${HOME}/${p#\~/}"
  else
    printf '%s\n' "$p"
  fi
}

host_has_hardware_vulkan() {
  if [[ "$NVIDIA_ENABLED" == true ]]; then
    return 0
  fi
  if command -v vulkaninfo >/dev/null 2>&1; then
    grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU' <<<"$(vulkaninfo --summary 2>/dev/null || true)"
    return $?
  fi
  compgen -G "/dev/dri/renderD*" >/dev/null
}

vulkan_passthrough_enabled() {
  ((${#RESOLVED_GPU_DEVICES[@]} > 0)) && host_has_hardware_vulkan
}

resolve_kpipewire_vulkan_source() {
  RESOLVED_KPIPEWIRE_SOURCE_MODE=""
  RESOLVED_KPIPEWIRE_LOCAL_DIR=""
  RESOLVED_KPIPEWIRE_GIT_REPO=""
  RESOLVED_KPIPEWIRE_GIT_BRANCH=""
  RESOLVED_KPIPEWIRE_GIT_SUBDIR=""

  if [[ "$WORKAROUND_KPIPEWIRE_VULKAN" != true ]]; then
    return 0
  fi

  local repo_raw="$KPIPEWIRE_VULKAN_REPO"
  local path_raw="$KPIPEWIRE_VULKAN_PATH"
  local branch="$KPIPEWIRE_VULKAN_BRANCH"
  local repo_is_local=false
  local path_is_local=false

  if [[ "$repo_raw" == /* || "$repo_raw" == "~" || "$repo_raw" == \~/* || "$repo_raw" == ./* || "$repo_raw" == ../* || -d "$repo_raw" ]]; then
    repo_is_local=true
  fi

  if [[ -n "$path_raw" ]]; then
    if [[ "$path_raw" == /* || "$path_raw" == "~" || "$path_raw" == \~/* || "$path_raw" == ./* || "$path_raw" == ../* ]]; then
      path_is_local=true
    elif [[ "$repo_is_local" != true && "$KPIPEWIRE_VULKAN_REPO_EXPLICIT" != true && "$repo_raw" == "https://github.com/raldone01/kpipewire.git" && -d "$path_raw" ]]; then
      path_is_local=true
    fi
  fi

  if [[ "$repo_is_local" == true ]]; then
    local local_dir
    local_dir="$(expand_leading_tilde "$repo_raw")"
    if [[ "$local_dir" != /* ]]; then
      local_dir="$(pwd)/${local_dir}"
    fi
    if [[ -n "$path_raw" ]]; then
      if [[ "$path_is_local" == true ]]; then
        err "Cannot specify both a local --kpipewire-vulkan-repo ('${repo_raw}') and a separate local --kpipewire-vulkan-path ('${path_raw}'). Use a relative subdirectory for --kpipewire-vulkan-path or specify only one."
      fi
      local sub="${path_raw#/}"
      sub="${sub%/}"
      if [[ "$sub" == ".." || "$sub" == ../* || "$sub" == */.. || "$sub" == */../* ]]; then
        err "Invalid --kpipewire-vulkan-path '${path_raw}': parent directory traversal ('..') is not allowed."
      fi
      local_dir="${local_dir%/}/${sub}"
    fi
    [[ -d "$local_dir" ]] || err "Local kpipewire source directory not found: '${local_dir}'"
    [[ -f "${local_dir}/CMakeLists.txt" ]] || err "Local kpipewire source directory does not contain CMakeLists.txt: '${local_dir}'"
    RESOLVED_KPIPEWIRE_SOURCE_MODE="local"
    RESOLVED_KPIPEWIRE_LOCAL_DIR="$(cd "$local_dir" && pwd)"
  elif [[ "$path_is_local" == true ]]; then
    local local_dir
    local_dir="$(expand_leading_tilde "$path_raw")"
    if [[ "$local_dir" != /* ]]; then
      local_dir="$(pwd)/${local_dir}"
    fi
    [[ -d "$local_dir" ]] || err "Local kpipewire source directory not found: '${local_dir}'"
    [[ -f "${local_dir}/CMakeLists.txt" ]] || err "Local kpipewire source directory does not contain CMakeLists.txt: '${local_dir}'"
    RESOLVED_KPIPEWIRE_SOURCE_MODE="local"
    RESOLVED_KPIPEWIRE_LOCAL_DIR="$(cd "$local_dir" && pwd)"
  else
    [[ -n "$repo_raw" ]] || err "Invalid --kpipewire-vulkan-repo: repository URL cannot be empty."
    [[ -n "$branch" ]] || err "Invalid --kpipewire-vulkan-branch: branch name cannot be empty."
    local sub=""
    if [[ -n "$path_raw" ]]; then
      sub="${path_raw#/}"
      sub="${sub%/}"
      if [[ "$sub" == ".." || "$sub" == ../* || "$sub" == */.. || "$sub" == */../* ]]; then
        err "Invalid --kpipewire-vulkan-path '${path_raw}': parent directory traversal ('..') is not allowed."
      fi
    fi
    RESOLVED_KPIPEWIRE_SOURCE_MODE="git"
    RESOLVED_KPIPEWIRE_GIT_REPO="$repo_raw"
    RESOLVED_KPIPEWIRE_GIT_BRANCH="$branch"
    RESOLVED_KPIPEWIRE_GIT_SUBDIR="$sub"
  fi
}

apply_kpipewire_vulkan_workaround() {
  local ct="$1"
  if [[ -z "$RESOLVED_KPIPEWIRE_SOURCE_MODE" ]]; then
    resolve_kpipewire_vulkan_source
  fi

  if [[ "$RESOLVED_KPIPEWIRE_SOURCE_MODE" == "local" ]]; then
    log "Workaround kpipewire-vulkan: building local FFmpeg from git (${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}) and kpipewire from '${RESOLVED_KPIPEWIRE_LOCAL_DIR}' into /usr/local/lib64..."
  else
    log "Workaround kpipewire-vulkan: building local FFmpeg from git (${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}) and kpipewire (${RESOLVED_KPIPEWIRE_GIT_REPO} @ ${RESOLVED_KPIPEWIRE_GIT_BRANCH}${RESOLVED_KPIPEWIRE_GIT_SUBDIR:+/${RESOLVED_KPIPEWIRE_GIT_SUBDIR}}) into /usr/local/lib64..."
  fi

  # RPM Fusion Free provides x264-devel for FFmpeg --enable-libx264
  ensure_rpmfusion_free "$ct"

  retry_cmd "Install FFmpeg-git and kpipewire-vulkan build dependencies" \
    incus exec "$ct" -- dnf install -y --allowerasing \
    git gcc gcc-c++ make nasm cmake ninja-build pkgconf-pkg-config diffutils \
    extra-cmake-modules \
    qt6-qtbase-devel qt6-qtbase-private-devel qt6-qtdeclarative-devel \
    kf6-ki18n-devel kf6-kcoreaddons-devel \
    pipewire-devel pipewire-utils libepoxy-devel \
    mesa-libEGL-devel mesa-libgbm-devel \
    vulkan-headers vulkan-loader-devel glslang glslc spirv-headers-devel \
    libdrm-devel libva-devel \
    libdav1d-devel x264-devel openh264 openh264-devel \
    libvpx-devel libwebp-devel opus-devel

  local ct_local_src=""
  if [[ "$RESOLVED_KPIPEWIRE_SOURCE_MODE" == "local" ]]; then
    ct_local_src="$(incus exec "$ct" -- mktemp -d /tmp/kpipewire-local-src.XXXXXX)"
    log "Workaround kpipewire-vulkan: copying local source tree '${RESOLVED_KPIPEWIRE_LOCAL_DIR}' into container..."
    tar -C "$RESOLVED_KPIPEWIRE_LOCAL_DIR" --exclude='.git' --exclude='build' --exclude='build-*' -cf - . |
      incus exec "$ct" -- tar -xf - -C "$ct_local_src"
  fi

  incus exec "$ct" -- env \
    KPIPEWIRE_SOURCE_MODE="$RESOLVED_KPIPEWIRE_SOURCE_MODE" \
    KPIPEWIRE_LOCAL_SRC="$ct_local_src" \
    KPIPEWIRE_VULKAN_REPO="$RESOLVED_KPIPEWIRE_GIT_REPO" \
    KPIPEWIRE_VULKAN_BRANCH="$RESOLVED_KPIPEWIRE_GIT_BRANCH" \
    KPIPEWIRE_VULKAN_SUBDIR="$RESOLVED_KPIPEWIRE_GIT_SUBDIR" \
    KPIPEWIRE_VULKAN_FFMPEG_REPO="$KPIPEWIRE_VULKAN_FFMPEG_REPO" \
    KPIPEWIRE_VULKAN_FFMPEG_PREFIX="$KPIPEWIRE_VULKAN_FFMPEG_PREFIX" \
    DOWNLOAD_RETRIES="$DOWNLOAD_RETRIES" \
    DOWNLOAD_RETRY_DELAY="$DOWNLOAD_RETRY_DELAY" \
    bash -s <<'REMOTE_EOF'
set -euo pipefail

BUILD_ROOT="$(mktemp -d /tmp/kpipewire-vulkan.XXXXXX)"
cleanup_build() {
  rm -rf "$BUILD_ROOT"
  if [[ -n "${KPIPEWIRE_LOCAL_SRC:-}" ]]; then
    rm -rf "$KPIPEWIRE_LOCAL_SRC"
  fi
}
trap cleanup_build EXIT

git_clone_with_retry() {
  local desc="$1" dest="$2"
  shift 2
  local attempt=1 delay="$DOWNLOAD_RETRY_DELAY"
  while true; do
    rm -rf "$dest"
    if git clone "$@" "$dest"; then
      return 0
    fi
    if (( attempt >= DOWNLOAD_RETRIES )); then
      echo "ERROR: ${desc} failed after ${DOWNLOAD_RETRIES} attempt(s)." >&2
      return 1
    fi
    echo "WARNING: ${desc} failed (attempt ${attempt}/${DOWNLOAD_RETRIES}); retrying in ${delay}s..." >&2
    (( delay > 0 )) && sleep "$delay"
    attempt=$((attempt + 1))
    delay=$((delay * 2))
    (( delay > 60 )) && delay=60
  done
}

# 1. Build and install isolated local FFmpeg from git (required for FFmpeg >= 9.2 Vulkan Video fixes)
git_clone_with_retry "git clone FFmpeg (${KPIPEWIRE_VULKAN_FFMPEG_REPO})" "${BUILD_ROOT}/ffmpeg-src" \
  --depth=1 "$KPIPEWIRE_VULKAN_FFMPEG_REPO"

rm -rf "$KPIPEWIRE_VULKAN_FFMPEG_PREFIX"
mkdir -p "${BUILD_ROOT}/ffmpeg-build"
(
  cd "${BUILD_ROOT}/ffmpeg-build"
  "${BUILD_ROOT}/ffmpeg-src/configure" \
    --prefix="${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}" \
    --libdir="${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64" \
    --enable-shared \
    --disable-static \
    --disable-doc \
    --enable-gpl \
    --enable-vulkan \
    --enable-libdrm \
    --enable-vaapi \
    --enable-libdav1d \
    --enable-libx264 \
    --enable-libopenh264 \
    --enable-libvpx \
    --enable-libwebp \
    --enable-libopus \
    --extra-ldflags="-Wl,-rpath,${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64"
  make -j"$(nproc)"
  make install
)

# Verify local FFmpeg build includes required Vulkan filters and video encoders
FFMPEG_BIN="${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/bin/ffmpeg"
FFMPEG_FILTERS="$("$FFMPEG_BIN" -hide_banner -filters)"
for req_filter in hwmap scale_vulkan; do
  if ! grep -Eq "[[:space:]]${req_filter}[[:space:]]" <<<"$FFMPEG_FILTERS"; then
    echo "ERROR: Local FFmpeg-git build is missing required filter '${req_filter}'." >&2
    exit 1
  fi
done
FFMPEG_ENCODERS="$("$FFMPEG_BIN" -hide_banner -encoders)"
for req_encoder in h264_vulkan libx264 libopenh264 libvpx libwebp libopus; do
  if ! grep -Eq "[[:space:]]${req_encoder}[[:space:]]" <<<"$FFMPEG_ENCODERS"; then
    echo "ERROR: Local FFmpeg-git build is missing required encoder '${req_encoder}'." >&2
    exit 1
  fi
done

# 2. Obtain kpipewire source (either staged local host path or cloned git repo/branch/subdir)
if [[ "$KPIPEWIRE_SOURCE_MODE" == "local" ]]; then
  KPIPEWIRE_SRC_DIR="$KPIPEWIRE_LOCAL_SRC"
else
  git_clone_with_retry "git clone kpipewire (${KPIPEWIRE_VULKAN_REPO} @ ${KPIPEWIRE_VULKAN_BRANCH})" \
    "${BUILD_ROOT}/kpipewire-src" \
    --depth=1 --branch "$KPIPEWIRE_VULKAN_BRANCH" "$KPIPEWIRE_VULKAN_REPO"
  KPIPEWIRE_SRC_DIR="${BUILD_ROOT}/kpipewire-src"
  if [[ -n "$KPIPEWIRE_VULKAN_SUBDIR" ]]; then
    KPIPEWIRE_SRC_DIR="${KPIPEWIRE_SRC_DIR}/${KPIPEWIRE_VULKAN_SUBDIR}"
  fi
fi

if [[ ! -f "${KPIPEWIRE_SRC_DIR}/CMakeLists.txt" ]]; then
  echo "ERROR: kpipewire source directory '${KPIPEWIRE_SRC_DIR}' does not contain CMakeLists.txt." >&2
  exit 1
fi

# 3. Build and install kpipewire linked against the local FFmpeg-git prefix
PKG_CONFIG_PATH="${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64/pkgconfig" \
cmake -S "$KPIPEWIRE_SRC_DIR" -B "${BUILD_ROOT}/kpipewire-build" -G Ninja \
  -DCMAKE_BUILD_TYPE=RelWithDebInfo \
  -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DCMAKE_INSTALL_LIBDIR=lib64 \
  -DCMAKE_BUILD_RPATH="${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64" \
  -DCMAKE_INSTALL_RPATH="${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64:/usr/local/lib64" \
  -DBUILD_TESTING=OFF
cmake --build "${BUILD_ROOT}/kpipewire-build" -j"$(nproc)"
cmake --install "${BUILD_ROOT}/kpipewire-build"

cat <<'EOF' > /etc/ld.so.conf.d/00-kpipewire-vulkan.conf
/usr/local/lib64
EOF

# Persist /usr/local/lib64 precedence across every container boot: on NVIDIA containers
# (nvidia.runtime=true), Incus's nvidia-container-cli hook runs `ldconfig` with /usr/lib64
# as a positional arg before PID 1 starts (putting /usr/lib64 ahead of ld.so.conf.d), and
# systemd's built-in ldconfig.service is skipped. Running plain `ldconfig -X` at early boot
# restores /usr/local/lib64 precedence while preserving all host-mounted NVIDIA libraries.
cat <<'EOF' > /etc/systemd/system/kpipewire-vulkan-ldconfig.service
[Unit]
Description=Rebuild ld.so.cache so /usr/local/lib64 kpipewire override precedes /usr/lib64
DefaultDependencies=no
After=local-fs.target systemd-confext.service systemd-tmpfiles-setup.service ldconfig.service
Before=sysinit.target systemd-update-done.service shutdown.target
Conflicts=shutdown.target
ConditionPathExists=/etc/ld.so.conf.d/00-kpipewire-vulkan.conf

[Service]
Type=oneshot
RemainAfterExit=yes
ExecStart=/usr/sbin/ldconfig -X

[Install]
WantedBy=sysinit.target
EOF
systemctl daemon-reload
ldconfig
systemctl enable --now kpipewire-vulkan-ldconfig.service

# Verify ldconfig -p resolves libKPipeWireRecord.so.6 to /usr/local/lib64
KPW_RESOLVED="$(ldconfig -p | awk '/libKPipeWireRecord\.so\.6 /{print $NF; exit}')"
if [[ "$KPW_RESOLVED" != "/usr/local/lib64/libKPipeWireRecord.so.6" ]]; then
  echo "ERROR: ldconfig -p resolved libKPipeWireRecord.so.6 to '${KPW_RESOLVED:-<none>}' instead of /usr/local/lib64/libKPipeWireRecord.so.6" >&2
  ldconfig -p | grep 'libKPipeWireRecord\.so\.6' >&2 || true
  exit 1
fi

# Verify libKPipeWireRecord.so.6 resolves FFmpeg libraries from KPIPEWIRE_VULKAN_FFMPEG_PREFIX
KPW_LDD="$(ldd /usr/local/lib64/libKPipeWireRecord.so.6)"
for avlib in libavcodec libavfilter libavutil libavformat libswscale; do
  if ! grep -Fq "${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64/${avlib}.so" <<<"$KPW_LDD"; then
    echo "ERROR: /usr/local/lib64/libKPipeWireRecord.so.6 is not linked against ${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64/${avlib}.so" >&2
    printf '%s\n' "$KPW_LDD" >&2
    exit 1
  fi
done

# Verify /usr/bin/krdpserver resolves libKPipeWireRecord.so.6 and libavcodec.so from the overrides
KRDP_LDD="$(ldd /usr/bin/krdpserver)"
if ! grep -Fq "libKPipeWireRecord.so.6 => /usr/local/lib64/libKPipeWireRecord.so.6" <<<"$KRDP_LDD"; then
  echo "ERROR: /usr/bin/krdpserver does not resolve libKPipeWireRecord.so.6 to /usr/local/lib64/libKPipeWireRecord.so.6" >&2
  printf '%s\n' "$KRDP_LDD" >&2
  exit 1
fi
if ! grep -Fq "${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64/libavcodec.so" <<<"$KRDP_LDD"; then
  echo "ERROR: /usr/bin/krdpserver does not resolve libavcodec.so from ${KPIPEWIRE_VULKAN_FFMPEG_PREFIX}/lib64/" >&2
  printf '%s\n' "$KRDP_LDD" >&2
  exit 1
fi
REMOTE_EOF
}
# <<< END WORKAROUND: kpipewire-vulkan

configure_egress_only_acl() {
  local ct="$1"
  local acl_name="$EGRESS_ONLY_ACL_NAME"
  local -a private_cidrs=(
    # IPv4 private, CGNAT, link-local / cloud metadata, and loopback
    10.0.0.0/8
    172.16.0.0/12
    192.168.0.0/16
    100.64.0.0/10
    169.254.0.0/16
    127.0.0.0/8
    # IPv6 ULA, link-local, and loopback
    fc00::/7
    fe80::/10
    ::1/128
  )

  log "Configuring host-enforced egress-only Incus Network ACL '${acl_name}' (blocking private IPv4/IPv6 ranges)..."
  if ! incus network acl show "$acl_name" >/dev/null 2>&1; then
    incus network acl create "$acl_name" \
      --description "Block container egress to private/non-public IPv4 and IPv6 ranges (public internet only)"
  fi

  local existing_acl cidr
  existing_acl="$(incus network acl show "$acl_name")"
  for cidr in "${private_cidrs[@]}"; do
    if ! grep -Fq "destination: ${cidr}" <<<"$existing_acl"; then
      incus network acl rule add "$acl_name" egress action=reject destination="$cidr"
    fi
  done

  # Attach ACL to eth0: reject private egress, allow public internet egress,
  # and allow inbound connections (e.g., SSH/RDP from host) with stateful return traffic.
  incus config device override "$ct" eth0 \
    "security.acls=${acl_name}" \
    security.acls.default.egress.action=allow \
    security.acls.default.ingress.action=allow
}

resolve_rpm_cache_dir() {
  RESOLVED_RPM_CACHE_DIR=""
  if [[ "$RPM_CACHE" != true ]]; then
    return 0
  fi

  local base="${RPM_CACHE_DIR:-${SETUP_SCRIPT_DIR}/.rpm-cache}"
  if [[ "$base" == "~" ]]; then
    base="${HOME}"
  elif [[ "$base" == \~/* ]]; then
    base="${HOME}/${base#\~/}"
  fi

  if [[ "$base" != /* ]]; then
    base="$(pwd)/${base}"
  fi

  while [[ "$base" != "/" && "$base" == */ ]]; do
    base="${base%/}"
  done

  [[ "$base" != "/" ]] || err "Refusing to use '/' as --rpm-cache-dir."
  [[ ! -e "$base" || -d "$base" ]] || err "RPM cache path exists and is not a directory: '${base}'"

  RESOLVED_RPM_CACHE_DIR="${base}/fedora-${FEDORA_VERSION}"
  [[ ! -e "$RESOLVED_RPM_CACHE_DIR" || -d "$RESOLVED_RPM_CACHE_DIR" ]] ||
    err "RPM cache subdirectory exists and is not a directory: '${RESOLVED_RPM_CACHE_DIR}'"
}

attach_rpm_cache() {
  local ct="$1"
  [[ "$RPM_CACHE" == true && -n "$RESOLVED_RPM_CACHE_DIR" ]] || return 0

  mkdir -p "$RESOLVED_RPM_CACHE_DIR"
  log "Attaching local Fedora RPM cache '${RESOLVED_RPM_CACHE_DIR}' -> '/var/cache/libdnf5'..."
  incus config device add "$ct" rpm-cache disk \
    "source=${RESOLVED_RPM_CACHE_DIR}" \
    path=/var/cache/libdnf5 \
    shift=true
  RPM_CACHE_ATTACHED=true
}

enable_rpm_cache_in_container() {
  local ct="$1"
  [[ "$RPM_CACHE_ATTACHED" == true ]] || return 0

  incus exec "$ct" -- bash -s <<'REMOTE_EOF'
set -euo pipefail
mkdir -p /etc/dnf/libdnf5.conf.d
cat <<'EOF' > /etc/dnf/libdnf5.conf.d/99-rpm-cache.conf
[main]
keepcache=True
EOF
REMOTE_EOF
}

detach_rpm_cache() {
  local ct="$1" quiet="${2:-false}"
  [[ "$RPM_CACHE_ATTACHED" == true ]] || return 0

  local host_uid host_gid
  host_uid="$(id -u)"
  host_gid="$(id -g)"

  if [[ "$quiet" != true ]]; then
    log "Detaching local Fedora RPM cache from '${ct}'..."
  fi

  incus exec "$ct" -- env HOST_UID="$host_uid" HOST_GID="$host_gid" bash -s <<'REMOTE_EOF' >/dev/null 2>&1 || true
rm -f /etc/dnf/libdnf5.conf.d/99-rpm-cache.conf
if [[ -d /var/cache/libdnf5 ]]; then
  chown -R "${HOST_UID}:${HOST_GID}" /var/cache/libdnf5
fi
REMOTE_EOF

  if [[ "$quiet" == true ]]; then
    incus config device remove "$ct" rpm-cache >/dev/null 2>&1 || true
  else
    incus config device remove "$ct" rpm-cache
  fi
  RPM_CACHE_ATTACHED=false
}

is_valid_timezone_name() {
  local tz="$1"
  [[ -n "$tz" && "$tz" != "n/a" ]] || return 1
  [[ "$tz" =~ ^[A-Za-z0-9._+-]+(/[A-Za-z0-9._+-]+)*$ ]] || return 1
  [[ "$tz" != ".." && "$tz" != */.. && "$tz" != ../* && "$tz" != */../* ]] || return 1
  [[ "$tz" != "." && "$tz" != */. && "$tz" != ./* && "$tz" != */./* ]] || return 1
}

detect_host_timezone() {
  local localtime_path="${HOST_LOCALTIME_PATH:-/etc/localtime}"
  local timezone_file="${HOST_TIMEZONE_FILE:-/etc/timezone}"
  local use_timedatectl=true
  if [[ -n "${HOST_LOCALTIME_PATH:-}" || -n "${HOST_TIMEZONE_FILE:-}" ]]; then
    use_timedatectl=false
  fi

  local tz="" target=""

  # 1. Resolve /etc/localtime symlink into */zoneinfo/<Area/Location>
  if [[ -L "$localtime_path" ]]; then
    target="$(readlink -f "$localtime_path" 2>/dev/null || readlink "$localtime_path" 2>/dev/null || true)"
    if [[ "$target" =~ ^.*/zoneinfo/(posix/|right/)?(.+)$ ]]; then
      tz="${BASH_REMATCH[2]}"
      if is_valid_timezone_name "$tz"; then
        printf '%s\n' "$tz"
        return 0
      fi
    fi
  fi

  # 2. Query systemd timedatectl on the host
  if [[ "$use_timedatectl" == true ]] && command -v timedatectl >/dev/null 2>&1; then
    tz="$(timedatectl show -p Timezone --value 2>/dev/null | tr -d '\r' | sed -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//' || true)"
    if is_valid_timezone_name "$tz"; then
      printf '%s\n' "$tz"
      return 0
    fi
  fi

  # 3. Fall back to /etc/timezone (e.g. hosts where /etc/localtime is a copied file)
  if [[ -r "$timezone_file" ]]; then
    tz="$(awk '!/^[[:space:]]*#/ && NF { gsub(/^[[:space:]]+|[[:space:]]+$/, ""); print; exit }' "$timezone_file" 2>/dev/null | tr -d '\r' || true)"
    if is_valid_timezone_name "$tz"; then
      printf '%s\n' "$tz"
      return 0
    fi
  fi

  return 1
}

resolve_host_timezone() {
  RESOLVED_HOST_TIMEZONE=""
  if [[ "$HOST_TIMEZONE" != true ]]; then
    return 0
  fi

  local tz=""
  if tz="$(detect_host_timezone)"; then
    RESOLVED_HOST_TIMEZONE="$tz"
  else
    warn "Could not detect host timezone; container will keep its default timezone."
  fi
}

configure_container_timezone() {
  local ct="$1"
  if [[ "$HOST_TIMEZONE" != true || -z "$RESOLVED_HOST_TIMEZONE" ]]; then
    return 0
  fi

  log "Configuring container timezone to match host (${RESOLVED_HOST_TIMEZONE})..."
  incus exec "$ct" -- env HOST_TZ="$RESOLVED_HOST_TIMEZONE" bash -s <<'REMOTE_EOF'
set -euo pipefail
if [[ ! -f "/usr/share/zoneinfo/${HOST_TZ}" ]]; then
  echo "WARNING: Timezone '/usr/share/zoneinfo/${HOST_TZ}' not found in container; keeping default timezone." >&2
  exit 0
fi
if command -v timedatectl >/dev/null 2>&1 && timedatectl set-timezone "$HOST_TZ" >/dev/null 2>&1; then
  exit 0
fi
ln -sfn "../usr/share/zoneinfo/${HOST_TZ}" /etc/localtime
REMOTE_EOF
}

install_vscode() {
  local ct="$1"
  if [[ "$INSTALL_VSCODE" != true ]]; then
    return 0
  fi

  log "Installing Visual Studio Code inside container..."
  retry_cmd "Import Microsoft RPM GPG key" \
    incus exec "$ct" -- rpm --import https://packages.microsoft.com/keys/microsoft.asc
  incus exec "$ct" -- bash -s <<'REMOTE_EOF'
set -euo pipefail
cat <<'EOF' > /etc/yum.repos.d/vscode.repo
[code]
name=Visual Studio Code
baseurl=https://packages.microsoft.com/yumrepos/vscode
enabled=1
autorefresh=1
type=rpm-md
gpgcheck=1
gpgkey=https://packages.microsoft.com/keys/microsoft.asc
EOF
REMOTE_EOF
  retry_cmd "Install Visual Studio Code" \
    incus exec "$ct" -- dnf install -y code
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
NVM_TAG="$(git ls-remote --tags --sort=-v:refname https://github.com/nvm-sh/nvm.git 'v*' | awk -F/ '!/\^\{\}$/ {print $NF; exit}')"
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

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      -n | --name)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        CONTAINER_NAME="$2"
        shift 2
        ;;
      -u | --user)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        USERNAME="$2"
        shift 2
        ;;
      -k | --authorized-key)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        AUTHORIZED_KEY_INPUTS+=("$2")
        shift 2
        ;;
      -r | --resolution)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        RESOLUTION="$2"
        shift 2
        ;;
      -s | --scale)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        SCALE="$2"
        shift 2
        ;;
      --proxy-rdp-host-port)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        PROXY_RDP_HOST_PORT="$2"
        shift 2
        ;;
      --proxy-ssh-host-port)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        PROXY_SSH_HOST_PORT="$2"
        shift 2
        ;;
      -l | --listen-address)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        LISTEN_ADDRESS="$2"
        shift 2
        ;;
      --cpu)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        CPU_LIMIT="$2"
        shift 2
        ;;
      --memory)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        MEMORY_LIMIT="$2"
        shift 2
        ;;
      --memlock)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        MEMLOCK_LIMIT="$2"
        shift 2
        ;;
      --storage)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        STORAGE_LIMIT="$2"
        shift 2
        ;;
      --egress-only)
        EGRESS_ONLY=true
        shift
        ;;
      --no-egress-only)
        EGRESS_ONLY=false
        shift
        ;;
      --gpu)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        IFS=',' read -r -a _split_specs <<<"$2"
        GPU_SPECS+=("${_split_specs[@]}")
        shift 2
        ;;
      --no-gpu)
        GPU_SPECS=("none")
        shift
        ;;
      --vaapi)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        VAAPI_SPEC="$2"
        shift 2
        ;;
      --no-vaapi)
        VAAPI_SPEC="none"
        shift
        ;;
      --docker)
        INSTALL_DOCKER=true
        shift
        ;;
      --no-docker)
        INSTALL_DOCKER=false
        shift
        ;;
      --cuda)
        INSTALL_CUDA=true
        shift
        ;;
      --no-cuda)
        INSTALL_CUDA=false
        shift
        ;;
      --dev-tools)
        INSTALL_DEV_TOOLS=true
        shift
        ;;
      --no-dev-tools)
        INSTALL_DEV_TOOLS=false
        shift
        ;;
      --vscode)
        INSTALL_VSCODE=true
        shift
        ;;
      --no-vscode)
        INSTALL_VSCODE=false
        shift
        ;;
      --antigravity)
        INSTALL_ANTIGRAVITY=true
        shift
        ;;
      --no-antigravity)
        INSTALL_ANTIGRAVITY=false
        shift
        ;;
      --browsers)
        INSTALL_BROWSERS=true
        shift
        ;;
      --no-browsers)
        INSTALL_BROWSERS=false
        shift
        ;;
      --nonfree-ffmpeg)
        INSTALL_NONFREE_FFMPEG=true
        shift
        ;;
      --no-nonfree-ffmpeg)
        INSTALL_NONFREE_FFMPEG=false
        shift
        ;;
      # >>> BEGIN WORKAROUND: lxc/incus#4543
      --no-workaround-incus-4543)
        WORKAROUND_INCUS_4543=false
        shift
        ;;
      --workaround-incus-4543)
        WORKAROUND_INCUS_4543=true
        shift
        ;;
      # <<< END WORKAROUND: lxc/incus#4543
      # >>> BEGIN WORKAROUND: kpipewire-vulkan
      --workaround-kpipewire-vulkan)
        WORKAROUND_KPIPEWIRE_VULKAN=true
        shift
        ;;
      --no-workaround-kpipewire-vulkan)
        WORKAROUND_KPIPEWIRE_VULKAN=false
        shift
        ;;
      --kpipewire-vulkan-repo)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        WORKAROUND_KPIPEWIRE_VULKAN=true
        KPIPEWIRE_VULKAN_REPO="$2"
        KPIPEWIRE_VULKAN_REPO_EXPLICIT=true
        shift 2
        ;;
      --kpipewire-vulkan-branch)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        WORKAROUND_KPIPEWIRE_VULKAN=true
        KPIPEWIRE_VULKAN_BRANCH="$2"
        shift 2
        ;;
      --kpipewire-vulkan-path)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        WORKAROUND_KPIPEWIRE_VULKAN=true
        KPIPEWIRE_VULKAN_PATH="$2"
        shift 2
        ;;
      # <<< END WORKAROUND: kpipewire-vulkan
      --fedora-version)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        FEDORA_VERSION="$2"
        shift 2
        ;;
      --host-timezone)
        HOST_TIMEZONE=true
        shift
        ;;
      --no-host-timezone)
        HOST_TIMEZONE=false
        shift
        ;;
      --rpm-cache)
        RPM_CACHE=true
        shift
        ;;
      --no-rpm-cache)
        RPM_CACHE=false
        RPM_CACHE_DIR=""
        shift
        ;;
      --rpm-cache-dir)
        [[ $# -ge 2 ]] || err "Missing value for $1"
        RPM_CACHE=true
        RPM_CACHE_DIR="$2"
        shift 2
        ;;
      --recreate)
        RECREATE=true
        shift
        ;;
      --no-recreate)
        RECREATE=false
        shift
        ;;
      --print-command)
        PRINT_COMMAND=true
        shift
        ;;
      -h | --help)
        usage
        exit 0
        ;;
      *)
        err "Unknown option: $1 (use --help for usage)"
        ;;
    esac
  done

  # Default GPU spec from env if no --gpu flag was passed
  if [[ ${#GPU_SPECS[@]} -eq 0 ]]; then
    IFS=',' read -r -a GPU_SPECS <<<"$GPU_SPEC"
  fi
}

normalize_memlock_part() {
  local raw="$1"
  local lower="${raw,,}"
  if [[ "$lower" == "unlimited" ]]; then
    printf 'unlimited\n'
    return 0
  fi

  if [[ "$raw" =~ ^(0|[1-9][0-9]*)$ ]]; then
    local max_u64="18446744073709551615"
    # Compare equal-length decimal strings to avoid signed integer overflow.
    # shellcheck disable=SC2071
    if ((${#raw} > ${#max_u64})) || { ((${#raw} == ${#max_u64})) && [[ "$raw" > "$max_u64" ]]; }; then
      return 1
    fi
    printf '%s\n' "$raw"
    return 0
  fi

  if [[ "$raw" =~ ^(0|[1-9][0-9]*)([KkMmGgTtPpEe][iI]?[Bb]|[Bb])$ ]]; then
    local num="${BASH_REMATCH[1]}"
    local unit="${BASH_REMATCH[2],,}"
    local mult=1
    case "$unit" in
      b) mult=1 ;;
      kb) mult=1000 ;;
      kib) mult=1024 ;;
      mb) mult=1000000 ;;
      mib) mult=1048576 ;;
      gb) mult=1000000000 ;;
      gib) mult=1073741824 ;;
      tb) mult=1000000000000 ;;
      tib) mult=1099511627776 ;;
      pb) mult=1000000000000000 ;;
      pib) mult=1125899906842624 ;;
      eb) mult=1000000000000000000 ;;
      eib) mult=1152921504606846976 ;;
      *) return 1 ;;
    esac
    local max_i64=9223372036854775807
    local max_num=$((max_i64 / mult))
    # Compare equal-length decimal strings to avoid signed integer overflow.
    # shellcheck disable=SC2071
    if ((${#num} > ${#max_num})) || { ((${#num} == ${#max_num})) && [[ "$num" > "$max_num" ]]; }; then
      return 1
    fi
    printf '%s\n' "$((num * mult))"
    return 0
  fi

  return 1
}

normalize_memlock_limit() {
  local raw="$1"
  if [[ "$raw" == *:* ]]; then
    local soft_raw="${raw%%:*}"
    local hard_raw="${raw#*:}"
    if [[ -z "$soft_raw" || -z "$hard_raw" || "$hard_raw" == *:* ]]; then
      return 1
    fi
    local soft_val hard_val
    soft_val="$(normalize_memlock_part "$soft_raw")" || return 1
    hard_val="$(normalize_memlock_part "$hard_raw")" || return 1
    if [[ "$soft_val" == "unlimited" && "$hard_val" != "unlimited" ]]; then
      return 1
    fi
    if [[ "$soft_val" != "unlimited" && "$hard_val" != "unlimited" ]]; then
      if ((${#soft_val} > ${#hard_val})) || { ((${#soft_val} == ${#hard_val})) && [[ "$soft_val" > "$hard_val" ]]; }; then
        return 1
      fi
    fi
    printf '%s:%s\n' "$soft_val" "$hard_val"
    return 0
  fi

  normalize_memlock_part "$raw"
}

validate_inputs() {
  [[ "$CONTAINER_NAME" =~ ^[a-zA-Z0-9][a-zA-Z0-9-]{0,62}$ ]] ||
    err "Invalid container name '$CONTAINER_NAME'. Use letters, digits, and hyphens."

  [[ "$USERNAME" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] ||
    err "Invalid username '$USERNAME'. Use lowercase letters, digits, underscores, or hyphens."

  [[ "$USERNAME" != "root" ]] ||
    err "Username must be a non-root user."

  if [[ -n "$PROXY_RDP_HOST_PORT" ]]; then
    if ! [[ "$PROXY_RDP_HOST_PORT" =~ ^[0-9]+$ ]] || ((PROXY_RDP_HOST_PORT < 1 || PROXY_RDP_HOST_PORT > 65535)); then
      err "Invalid --proxy-rdp-host-port '$PROXY_RDP_HOST_PORT'."
    fi
  fi

  if [[ -n "$PROXY_SSH_HOST_PORT" ]]; then
    if ! [[ "$PROXY_SSH_HOST_PORT" =~ ^[0-9]+$ ]] || ((PROXY_SSH_HOST_PORT < 1 || PROXY_SSH_HOST_PORT > 65535)); then
      err "Invalid --proxy-ssh-host-port '$PROXY_SSH_HOST_PORT'."
    fi
  fi

  if [[ -n "$PROXY_RDP_HOST_PORT" && -n "$PROXY_SSH_HOST_PORT" && "$PROXY_RDP_HOST_PORT" == "$PROXY_SSH_HOST_PORT" ]]; then
    err "--proxy-rdp-host-port and --proxy-ssh-host-port must be different ports (both set to '${PROXY_RDP_HOST_PORT}')."
  fi

  [[ "$SCALE" =~ ^(0\.[0-9]*[1-9][0-9]*|[1-9][0-9]*(\.[0-9]+)?)$ ]] ||
    err "Invalid scale factor '$SCALE'. Must be a positive number (e.g. 1, 1.25, 1.5, 2)."

  if [[ -n "$CPU_LIMIT" ]]; then
    if [[ "$CPU_LIMIT" =~ ^[0-9]+$ ]]; then
      ((CPU_LIMIT >= 1)) || err "Invalid --cpu '$CPU_LIMIT'. Must be at least 1."
    elif [[ ! "$CPU_LIMIT" =~ ^[0-9]+(-[0-9]+)?(,[0-9]+(-[0-9]+)?)*$ ]]; then
      err "Invalid --cpu '$CPU_LIMIT'. Use a positive integer (e.g. 4) or CPU pin list/range (e.g. 0-3, 0,2-3)."
    fi
  fi

  if [[ -n "$MEMORY_LIMIT" ]]; then
    [[ "$MEMORY_LIMIT" =~ ^([1-9][0-9]*([KkMmGgTtPpEe][iI]?[Bb])|[1-9][0-9]?%|100%)$ ]] ||
      err "Invalid --memory '$MEMORY_LIMIT'. Use a size with unit (e.g. 8GiB, 4096MiB) or percentage (e.g. 50%)."
  fi

  RESOLVED_MEMLOCK_LIMIT=""
  if [[ -n "$MEMLOCK_LIMIT" ]]; then
    RESOLVED_MEMLOCK_LIMIT="$(normalize_memlock_limit "$MEMLOCK_LIMIT")" ||
      err "Invalid --memlock '$MEMLOCK_LIMIT'. Use bytes (e.g. 214748364800), a size with unit (e.g. 200GiB), 'unlimited', or soft:hard (soft <= hard)."
  fi

  if [[ -n "$STORAGE_LIMIT" ]]; then
    [[ "$STORAGE_LIMIT" =~ ^[1-9][0-9]*([KkMmGgTtPpEe][iI]?[Bb])$ ]] ||
      err "Invalid --storage '$STORAGE_LIMIT'. Use a size with unit (e.g. 40GiB, 100GB)."
  fi

  [[ "$DOWNLOAD_RETRIES" =~ ^[1-9][0-9]*$ ]] ||
    err "Invalid DOWNLOAD_RETRIES '$DOWNLOAD_RETRIES'. Must be a positive integer."

  [[ "$DOWNLOAD_RETRY_DELAY" =~ ^[0-9]+$ ]] ||
    err "Invalid DOWNLOAD_RETRY_DELAY '$DOWNLOAD_RETRY_DELAY'. Must be a non-negative integer (seconds)."

  # Parse resolution preset
  case "${RESOLUTION,,}" in
    hd | fhd | 1080p)
      WIDTH=1920
      HEIGHT=1080
      ;;
    4k | uhd | 2160p)
      WIDTH=3840
      HEIGHT=2160
      ;;
    *)
      if [[ "$RESOLUTION" =~ ^([0-9]+)x([0-9]+)$ ]]; then
        WIDTH="${BASH_REMATCH[1]}"
        HEIGHT="${BASH_REMATCH[2]}"
        ((WIDTH >= 640 && HEIGHT >= 480)) || err "Resolution must be at least 640x480."
      else
        err "Unsupported resolution '$RESOLUTION'. Use 'hd', '4k', or WIDTHxHEIGHT (e.g. 2560x1440)."
      fi
      ;;
  esac
}

render_kwin_output_config() {
  local width="$1" height="$2" scale="$3"
  cat <<EOF
[
    {
        "data": [
            {
                "connectorName": "Virtual-0",
                "mode": {
                    "basic": {
                        "height": ${height},
                        "refreshRate": 60000,
                        "width": ${width}
                    },
                    "flags": 1
                },
                "scale": ${scale},
                "uuid": "00000000-0000-0000-0000-000000000000"
            }
        ],
        "name": "outputs"
    },
    {
        "data": [
            {
                "lidClosed": false,
                "outputs": [
                    {
                        "enabled": true,
                        "outputIndex": 0,
                        "position": {
                            "x": 0,
                            "y": 0
                        },
                        "priority": 1,
                        "replicationSource": ""
                    }
                ]
            }
        ],
        "name": "setups"
    }
]
EOF
}

render_kwallet_init_script() {
  cat <<'EOF'
import hashlib
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

PBKDF2_ITERATIONS = 50000
PBKDF2_KEYSIZE = 56
SALT_SIZE = 56


def find_kwallet_daemon():
    for path in ("/usr/bin/ksecretd", "/usr/bin/kwalletd6"):
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    raise RuntimeError("Neither /usr/bin/ksecretd nor /usr/bin/kwalletd6 is installed")


def check_wallet_unlocked(daemon, env):
    try:
        if os.path.basename(daemon) == "ksecretd":
            # Secret Service API provided by ksecretd (KF6 >= 6.14 / Fedora 45+)
            res = subprocess.run(
                [
                    "busctl",
                    "--user",
                    "--auto-start=false",
                    "get-property",
                    "org.freedesktop.secrets",
                    "/org/freedesktop/secrets/aliases/default",
                    "org.freedesktop.Secret.Collection",
                    "Locked",
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            if res.returncode == 0:
                out = res.stdout.strip()
                if out == "b false":
                    return True
                if out == "b true":
                    return False
        else:
            # Legacy kwalletd6 D-Bus interface (older Plasma 6 releases)
            res2 = subprocess.run(
                [
                    "busctl",
                    "--user",
                    "--auto-start=false",
                    "call",
                    "org.kde.kwalletd6",
                    "/modules/kwalletd6",
                    "org.kde.KWallet",
                    "isOpen",
                    "s",
                    "kdewallet",
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            if res2.returncode == 0:
                out2 = res2.stdout.strip()
                if out2 == "b true":
                    return True
                if out2 == "b false":
                    return False
    except subprocess.TimeoutExpired:
        return None

    return None


def main():
    password = sys.stdin.buffer.read()
    if not password:
        raise RuntimeError("Empty password provided on stdin for KWallet initialization")

    daemon = find_kwallet_daemon()
    home = os.environ["HOME"]
    config_dir = os.environ.get("XDG_CONFIG_HOME") or os.path.join(home, ".config")
    data_dir = os.environ.get("XDG_DATA_HOME") or os.path.join(home, ".local", "share")
    kwallet_dir = os.path.join(data_dir, "kwalletd")

    os.makedirs(config_dir, mode=0o700, exist_ok=True)
    os.makedirs(kwallet_dir, mode=0o700, exist_ok=True)
    os.chmod(kwallet_dir, 0o700)

    kwalletrc_path = os.path.join(config_dir, "kwalletrc")
    if not os.path.exists(kwalletrc_path):
        with open(kwalletrc_path, "w", encoding="utf-8") as f:
            f.write("[Wallet]\nDefault Wallet=kdewallet\nEnabled=true\nFirst Use=false\n")
        os.chmod(kwalletrc_path, 0o600)

    salt_path = os.path.join(kwallet_dir, "kdewallet.salt")
    kwl_path = os.path.join(kwallet_dir, "kdewallet.kwl")

    if os.path.isfile(kwl_path) and os.path.isfile(salt_path) and os.path.getsize(salt_path) == SALT_SIZE:
        with open(salt_path, "rb") as f:
            salt = f.read()
    else:
        salt = os.urandom(SALT_SIZE)
        with open(salt_path, "wb") as f:
            f.write(salt)
        os.chmod(salt_path, 0o600)

    key = hashlib.pbkdf2_hmac("sha512", password, salt, PBKDF2_ITERATIONS, dklen=PBKDF2_KEYSIZE)

    tmp_sock_dir = tempfile.mkdtemp(prefix="kwallet-init-")
    proc = None
    try:
        os.chmod(tmp_sock_dir, 0o700)
        sock_path = os.path.join(tmp_sock_dir, "kwallet.sock")

        env = {
            "HOME": home,
            "USER": os.environ.get("USER", ""),
            "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
            "LANG": os.environ.get("LANG", "C.UTF-8"),
            "XDG_CONFIG_HOME": config_dir,
            "XDG_DATA_HOME": data_dir,
            "XDG_RUNTIME_DIR": os.environ.get("XDG_RUNTIME_DIR", tmp_sock_dir),
            "QT_QPA_PLATFORM": "offscreen",
            "PAM_KWALLET5_LOGIN": sock_path,
        }
        if "DBUS_SESSION_BUS_ADDRESS" in os.environ:
            env["DBUS_SESSION_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"]

        r_fd, w_fd = os.pipe()
        os.set_inheritable(r_fd, True)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        os.chmod(sock_path, 0o600)
        srv.listen(5)
        os.set_inheritable(srv.fileno(), True)

        os.write(w_fd, key)
        os.close(w_fd)

        proc = subprocess.Popen(
            [daemon, "--pam-login", str(r_fd), str(srv.fileno())],
            pass_fds=(r_fd, srv.fileno()),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        os.close(r_fd)
        srv.close()

        cli = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        cli.connect(sock_path)
        cli.sendall("".join(f"{k}={v}\n" for k, v in env.items()).encode("utf-8"))
        cli.close()

        deadline = time.monotonic() + 15.0
        unlocked = None
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                _, err_out = proc.communicate(timeout=3)
                raise RuntimeError(f"{daemon} exited early (rc={proc.returncode}): {err_out.strip()}")
            state = check_wallet_unlocked(daemon, env)
            if state is True and os.path.isfile(kwl_path) and os.path.getsize(kwl_path) > 0:
                unlocked = True
                break
            if state is False:
                unlocked = False
                break
            time.sleep(0.1)

        if unlocked is False:
            raise RuntimeError("KWallet did not unlock with the supplied password")
        if unlocked is not True:
            raise RuntimeError("Timed out waiting for KWallet initialization over D-Bus")
    finally:
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
        shutil.rmtree(tmp_sock_dir, ignore_errors=True)

    if not os.path.isfile(kwl_path) or os.path.getsize(kwl_path) == 0:
        raise RuntimeError(f"Expected non-empty KWallet file at {kwl_path}")
    os.chmod(kwl_path, 0o600)
    os.chmod(salt_path, 0o600)


if __name__ == "__main__":
    main()
EOF
}

resolve_effective_options() {
  case "${INSTALL_CUDA,,}" in
    auto)
      if [[ "$NVIDIA_ENABLED" == true ]]; then
        INSTALL_CUDA=true
      else
        INSTALL_CUDA=false
      fi
      ;;
    true | false)
      INSTALL_CUDA="${INSTALL_CUDA,,}"
      ;;
    *)
      err "Invalid INSTALL_CUDA value '${INSTALL_CUDA}'. Use auto, true, or false."
      ;;
  esac

  # >>> BEGIN WORKAROUND: lxc/incus#4543
  case "${WORKAROUND_INCUS_4543,,}" in
    auto)
      local incus_ver=""
      incus_ver="$(get_host_incus_version 2>/dev/null || true)"
      if [[ "$NVIDIA_ENABLED" == true && -n "$incus_ver" ]] && incus_version_affected_by_4543 "$incus_ver"; then
        WORKAROUND_INCUS_4543_EFFECTIVE=true
        WORKAROUND_INCUS_4543_AUTO_VER="$incus_ver"
      else
        WORKAROUND_INCUS_4543_EFFECTIVE=false
        WORKAROUND_INCUS_4543_AUTO_VER=""
      fi
      ;;
    true)
      WORKAROUND_INCUS_4543_EFFECTIVE=true
      WORKAROUND_INCUS_4543_AUTO_VER=""
      ;;
    false)
      WORKAROUND_INCUS_4543_EFFECTIVE=false
      WORKAROUND_INCUS_4543_AUTO_VER=""
      ;;
    *)
      err "Invalid WORKAROUND_INCUS_4543 value '${WORKAROUND_INCUS_4543}'. Use auto, true, or false."
      ;;
  esac
  # <<< END WORKAROUND: lxc/incus#4543

  # >>> BEGIN WORKAROUND: kpipewire-vulkan
  case "${WORKAROUND_KPIPEWIRE_VULKAN,,}" in
    auto)
      if vulkan_passthrough_enabled; then
        WORKAROUND_KPIPEWIRE_VULKAN=true
      else
        WORKAROUND_KPIPEWIRE_VULKAN=false
      fi
      ;;
    true | false)
      WORKAROUND_KPIPEWIRE_VULKAN="${WORKAROUND_KPIPEWIRE_VULKAN,,}"
      ;;
    *)
      err "Invalid WORKAROUND_KPIPEWIRE_VULKAN value '${WORKAROUND_KPIPEWIRE_VULKAN}'. Use auto, true, or false."
      ;;
  esac
  # <<< END WORKAROUND: kpipewire-vulkan

  case "${HOST_TIMEZONE,,}" in
    true | false)
      HOST_TIMEZONE="${HOST_TIMEZONE,,}"
      ;;
    *)
      err "Invalid HOST_TIMEZONE value '${HOST_TIMEZONE}'. Use true or false."
      ;;
  esac
}

print_resolved_command() {
  local prog="${1:-${BASH_SOURCE[0]}}"
  local -a cmd=("$prog")
  local key spec

  cmd+=(--name "$CONTAINER_NAME")
  cmd+=(--user "$USERNAME")
  for key in "${AUTHORIZED_KEY_INPUTS[@]}"; do
    cmd+=(--authorized-key "$key")
  done
  cmd+=(--resolution "$RESOLUTION")
  cmd+=(--scale "$SCALE")
  if [[ -n "$PROXY_RDP_HOST_PORT" ]]; then
    cmd+=(--proxy-rdp-host-port "$PROXY_RDP_HOST_PORT")
  fi
  if [[ -n "$PROXY_SSH_HOST_PORT" ]]; then
    cmd+=(--proxy-ssh-host-port "$PROXY_SSH_HOST_PORT")
  fi
  cmd+=(--listen-address "$LISTEN_ADDRESS")
  if [[ -n "$CPU_LIMIT" ]]; then
    cmd+=(--cpu "$CPU_LIMIT")
  fi
  if [[ -n "$MEMORY_LIMIT" ]]; then
    cmd+=(--memory "$MEMORY_LIMIT")
  fi
  if [[ -n "$MEMLOCK_LIMIT" ]]; then
    cmd+=(--memlock "$MEMLOCK_LIMIT")
  fi
  if [[ -n "$STORAGE_LIMIT" ]]; then
    cmd+=(--storage "$STORAGE_LIMIT")
  fi
  if [[ "$EGRESS_ONLY" == true ]]; then
    cmd+=(--egress-only)
  else
    cmd+=(--no-egress-only)
  fi

  if [[ ${#GPU_SPECS[@]} -eq 1 && "${GPU_SPECS[0],,}" == "none" ]]; then
    cmd+=(--no-gpu)
  else
    for spec in "${GPU_SPECS[@]}"; do
      cmd+=(--gpu "$spec")
    done
  fi

  if [[ "${VAAPI_SPEC,,}" == "none" ]]; then
    cmd+=(--no-vaapi)
  else
    cmd+=(--vaapi "$VAAPI_SPEC")
  fi

  if [[ "$INSTALL_DOCKER" == true ]]; then
    cmd+=(--docker)
  else
    cmd+=(--no-docker)
  fi
  if [[ "$INSTALL_CUDA" == true ]]; then
    cmd+=(--cuda)
  else
    cmd+=(--no-cuda)
  fi
  if [[ "$INSTALL_DEV_TOOLS" == true ]]; then
    cmd+=(--dev-tools)
  else
    cmd+=(--no-dev-tools)
  fi
  if [[ "$INSTALL_VSCODE" == true ]]; then
    cmd+=(--vscode)
  else
    cmd+=(--no-vscode)
  fi
  if [[ "$INSTALL_ANTIGRAVITY" == true ]]; then
    cmd+=(--antigravity)
  else
    cmd+=(--no-antigravity)
  fi
  if [[ "$INSTALL_BROWSERS" == true ]]; then
    cmd+=(--browsers)
  else
    cmd+=(--no-browsers)
  fi
  if [[ "$INSTALL_NONFREE_FFMPEG" == true ]]; then
    cmd+=(--nonfree-ffmpeg)
  else
    cmd+=(--no-nonfree-ffmpeg)
  fi
  # >>> BEGIN WORKAROUND: lxc/incus#4543
  if [[ "$WORKAROUND_INCUS_4543_EFFECTIVE" == true ]]; then
    cmd+=(--workaround-incus-4543)
  else
    cmd+=(--no-workaround-incus-4543)
  fi
  # <<< END WORKAROUND: lxc/incus#4543
  # >>> BEGIN WORKAROUND: kpipewire-vulkan
  if [[ "$WORKAROUND_KPIPEWIRE_VULKAN" == true ]]; then
    cmd+=(--workaround-kpipewire-vulkan)
    if [[ "$RESOLVED_KPIPEWIRE_SOURCE_MODE" == "local" ]]; then
      cmd+=(--kpipewire-vulkan-path "$RESOLVED_KPIPEWIRE_LOCAL_DIR")
    else
      cmd+=(--kpipewire-vulkan-repo "${RESOLVED_KPIPEWIRE_GIT_REPO:-$KPIPEWIRE_VULKAN_REPO}")
      cmd+=(--kpipewire-vulkan-branch "${RESOLVED_KPIPEWIRE_GIT_BRANCH:-$KPIPEWIRE_VULKAN_BRANCH}")
      if [[ -n "$RESOLVED_KPIPEWIRE_GIT_SUBDIR" ]]; then
        cmd+=(--kpipewire-vulkan-path "$RESOLVED_KPIPEWIRE_GIT_SUBDIR")
      fi
    fi
  else
    cmd+=(--no-workaround-kpipewire-vulkan)
  fi
  # <<< END WORKAROUND: kpipewire-vulkan
  cmd+=(--fedora-version "$FEDORA_VERSION")
  if [[ "$HOST_TIMEZONE" == true ]]; then
    cmd+=(--host-timezone)
  else
    cmd+=(--no-host-timezone)
  fi
  if [[ "$RPM_CACHE" == true ]]; then
    if [[ -n "$RPM_CACHE_DIR" ]]; then
      cmd+=(--rpm-cache-dir "$RPM_CACHE_DIR")
    else
      cmd+=(--rpm-cache)
    fi
  else
    cmd+=(--no-rpm-cache)
  fi
  if [[ "$RECREATE" == true ]]; then
    cmd+=(--recreate)
  else
    cmd+=(--no-recreate)
  fi

  local out="" arg
  for arg in "${cmd[@]}"; do
    if [[ -n "$out" ]]; then
      out+=" "
    fi
    out+="$(printf '%q' "$arg")"
  done
  printf '%s\n' "$out"
}

main() {
  if [[ "${1:-}" == --update-antigravity ]]; then
    [[ $# -ge 2 && $# -le 3 && -n "$2" && "$2" != -* ]] ||
      err "Usage: $0 --update-antigravity CONTAINER [USERNAME]"
    local target_user="${3-$USERNAME}"
    [[ "$target_user" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || err "Invalid username"
    incus exec "$2" -- test -x /opt/antigravity/antigravity ||
      err "Check that '$2' is running and has Antigravity installed."
    incus exec "$2" -- id -u "$target_user" >/dev/null ||
      err "Cannot find user '$target_user' in '$2'."
    INSTALL_ANTIGRAVITY=true
    install_antigravity_app "$2"
    install_antigravity_cli "$2" "$target_user"
    return 0
  fi

  parse_args "$@"
  validate_inputs

  if [[ "$PRINT_COMMAND" == true ]]; then
    resolve_gpu_specs
    resolve_effective_options
    resolve_kpipewire_vulkan_source
    print_resolved_command "$0"
    return 0
  fi

  # Check Incus availability
  command -v incus >/dev/null 2>&1 || err "'incus' CLI not found. Install Incus first."

  if ! incus info >/dev/null 2>&1; then
    err "Cannot communicate with the Incus daemon. Ensure incus.service is running and your user is in the 'incus-admin' group (try 'newgrp incus-admin' or re-login)."
  fi

  # Resolve GPU, effective toggle options, VA-API, SSH authorized key, kpipewire source, RPM cache, and host timezone up-front so invalid inputs fail fast
  resolve_gpu_specs
  resolve_effective_options
  resolve_vaapi_support
  resolve_authorized_keys
  resolve_kpipewire_vulkan_source
  resolve_rpm_cache_dir
  resolve_host_timezone

  if [[ "$NVIDIA_ENABLED" == true ]]; then
    if ! command -v nvidia-container-cli >/dev/null 2>&1; then
      warn "'nvidia-container-cli' was not found on the host. Incus nvidia.runtime=true requires libnvidia-container / nvidia-container-toolkit on the host to inject host NVIDIA driver libraries."
    fi
  fi

  # Fail fast if container already exists and --recreate was not requested
  if [[ "$RECREATE" != true ]] && incus info "$CONTAINER_NAME" >/dev/null 2>&1; then
    err "Container '$CONTAINER_NAME' already exists. Pass --recreate to replace it or choose another --name."
  fi

  # Warn if any requested host proxy port is already bound
  if command -v ss >/dev/null 2>&1; then
    if [[ -n "$PROXY_RDP_HOST_PORT" ]] && ss -tln | grep -qE ":${PROXY_RDP_HOST_PORT}[[:space:]]"; then
      warn "Host TCP port ${PROXY_RDP_HOST_PORT} appears to already be in use. Adding the RDP proxy device may fail unless you pass a different --proxy-rdp-host-port."
    fi
    if [[ -n "$PROXY_SSH_HOST_PORT" ]] && ss -tln | grep -qE ":${PROXY_SSH_HOST_PORT}[[:space:]]"; then
      warn "Host TCP port ${PROXY_SSH_HOST_PORT} appears to already be in use. Adding the SSH proxy device may fail unless you pass a different --proxy-ssh-host-port."
    fi
  fi

  if [[ ${#RESOLVED_AUTHORIZED_KEYS[@]} -eq 0 ]]; then
    warn "No SSH authorized keys provided (--authorized-key). sshd requires public key auth; add keys to /home/${USERNAME}/.ssh/authorized_keys later to log in via SSH."
  fi

  # Ask for the container user password (used for both Linux and RDP via PAM) unless provided via env
  if [[ -z "${USER_PASSWORD:-}" ]]; then
    prompt_password "password" USER_PASSWORD
  fi

  # Write password and authorized keys to restricted temp files on host so secrets never appear in process args
  TMP_USER_PASS_FILE="$(mktemp)"
  TMP_AUTH_KEYS_FILE="$(mktemp)"
  chmod 600 "$TMP_USER_PASS_FILE" "$TMP_AUTH_KEYS_FILE"
  cleanup_setup() {
    rm -f "${TMP_USER_PASS_FILE:-}" "${TMP_AUTH_KEYS_FILE:-}"
    if [[ "$RPM_CACHE_ATTACHED" == true ]]; then
      detach_rpm_cache "$CONTAINER_NAME" true
    fi
  }
  trap cleanup_setup EXIT
  printf '%s\n' "$USER_PASSWORD" >"$TMP_USER_PASS_FILE"
  unset USER_PASSWORD
  if [[ ${#RESOLVED_AUTHORIZED_KEYS[@]} -gt 0 ]]; then
    printf '%s\n' "${RESOLVED_AUTHORIZED_KEYS[@]}" >"$TMP_AUTH_KEYS_FILE"
  fi

  if [[ "$RECREATE" == true ]] && incus info "$CONTAINER_NAME" >/dev/null 2>&1; then
    log "Deleting existing container '$CONTAINER_NAME' (--recreate)..."
    incus delete -f "$CONTAINER_NAME"
  fi

  log "Initializing Fedora ${FEDORA_VERSION} container '${CONTAINER_NAME}'..."
  retry_cmd "Initialize Fedora ${FEDORA_VERSION} container" \
    incus init "images:fedora/${FEDORA_VERSION}" "$CONTAINER_NAME"

  # Apply optional Incus CPU, memory, kernel memlock, and root disk storage limits before first boot
  if [[ -n "$CPU_LIMIT" ]]; then
    log "Setting CPU limit (limits.cpu=${CPU_LIMIT})..."
    incus config set "$CONTAINER_NAME" "limits.cpu=${CPU_LIMIT}"
  fi
  if [[ -n "$MEMORY_LIMIT" ]]; then
    log "Setting memory limit (limits.memory=${MEMORY_LIMIT})..."
    incus config set "$CONTAINER_NAME" "limits.memory=${MEMORY_LIMIT}"
  fi
  if [[ -n "$RESOLVED_MEMLOCK_LIMIT" ]]; then
    log "Setting kernel memlock limit (limits.kernel.memlock=${RESOLVED_MEMLOCK_LIMIT})..."
    incus config set "$CONTAINER_NAME" "limits.kernel.memlock=${RESOLVED_MEMLOCK_LIMIT}"
  fi
  if [[ -n "$STORAGE_LIMIT" ]]; then
    log "Setting root disk storage quota (root size=${STORAGE_LIMIT})..."
    incus config device override "$CONTAINER_NAME" root "size=${STORAGE_LIMIT}"
  fi
  if [[ "$EGRESS_ONLY" == true ]]; then
    configure_egress_only_acl "$CONTAINER_NAME"
  fi

  # Enable nesting and syscall interception for isolated Docker inside the container
  if [[ "$INSTALL_DOCKER" == true ]]; then
    log "Configuring container nesting and syscall interception for isolated Docker..."
    incus config set "$CONTAINER_NAME" \
      security.nesting=true \
      security.syscalls.intercept.mknod=true \
      security.syscalls.intercept.setxattr=true
  fi

  # Attach GPU device(s) and configure NVIDIA runtime before first boot
  if [[ ${#RESOLVED_GPU_DEVICES[@]} -gt 0 ]]; then
    gpu_idx=0
    for gpu_args in "${RESOLVED_GPU_DEVICES[@]}"; do
      dev_name="gpu${gpu_idx}"
      log "Attaching GPU device '${dev_name}' (${gpu_args})..."
      # shellcheck disable=SC2086
      incus config device add "$CONTAINER_NAME" "$dev_name" gpu $gpu_args
      gpu_idx=$((gpu_idx + 1))
    done
  fi

  if [[ "$NVIDIA_ENABLED" == true ]]; then
    log "Enabling Incus NVIDIA userspace runtime (nvidia.runtime=true, nvidia.driver.capabilities=all)..."
    incus config set "$CONTAINER_NAME" \
      nvidia.runtime=true \
      nvidia.driver.capabilities=all
    attach_nvidia_graphics_manifests "$CONTAINER_NAME"
  fi

  # Attach any explicitly requested extra VA-API render node(s)
  if [[ ${#VAAPI_EXTRA_NODES[@]} -gt 0 ]]; then
    va_idx=0
    for va_node in "${VAAPI_EXTRA_NODES[@]}"; do
      log "Attaching VA-API render node 'vaapi${va_idx}' (${va_node})..."
      incus config device add "$CONTAINER_NAME" "vaapi${va_idx}" unix-char \
        "source=${va_node}" \
        "path=${va_node}" \
        mode=0666
      va_idx=$((va_idx + 1))
    done
  fi

  # >>> BEGIN WORKAROUND: lxc/incus#4543
  if [[ "$WORKAROUND_INCUS_4543" != false ]]; then
    apply_incus_issue_4543_workaround "$CONTAINER_NAME"
  fi
  # <<< END WORKAROUND: lxc/incus#4543

  attach_rpm_cache "$CONTAINER_NAME"

  log "Starting container '${CONTAINER_NAME}'..."
  incus start "$CONTAINER_NAME"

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

  enable_rpm_cache_in_container "$CONTAINER_NAME"

  log "Installing full KDE Plasma Wayland desktop, KWallet, KRdp, PipeWire, Vulkan, and desktop applications (this may take a few minutes)..."
  CORE_EXTRA_PKGS=()
  # Fedora 45+ ships OpenSSL 4 as the system default; install OpenSSL 3 compatibility libraries by default
  if [[ "$FEDORA_VERSION" == "rawhide" ]] || { [[ "$FEDORA_VERSION" =~ ^[0-9]+$ ]] && ((FEDORA_VERSION >= 45)); }; then
    CORE_EXTRA_PKGS+=(openssl3-libs)
  fi
  retry_cmd "Install KDE Plasma, KRdp, and desktop essentials" \
    incus exec "$CONTAINER_NAME" -- dnf install -y \
    plasma-desktop \
    plasma-workspace \
    plasma-workspace-wallpapers \
    kwin \
    krdp \
    kscreen \
    kscreenlocker \
    powerdevil \
    plasma-systemsettings \
    plasma-milou \
    kdeplasma-addons \
    plasma-systemmonitor \
    kinfocenter \
    kmenuedit \
    plasma-integration \
    plasma-browser-integration \
    plasma-disks \
    plasma-vault \
    plasma-drkonqi \
    plasma-print-manager \
    aurorae \
    colord-kde \
    kde-cli-tools \
    kdesu \
    kdialog \
    khelpcenter \
    kdebugsettings \
    kde-settings-plasma \
    kde-settings-pulseaudio \
    kde-inotify-survey \
    xwaylandvideobridge \
    kf6-kwallet \
    kwalletmanager5 \
    pam-kwallet \
    polkit-kde \
    ksshaskpass \
    pinentry-qt \
    kaccounts-integration-qt6 \
    kaccounts-providers \
    signon-kwallet-extension \
    xdg-desktop-portal \
    xdg-desktop-portal-kde \
    xdg-desktop-portal-gtk \
    xdg-utils \
    xdg-user-dirs \
    pipewire \
    wireplumber \
    pipewire-pulseaudio \
    pipewire-utils \
    plasma-pa \
    phonon-qt6-backend-vlc \
    xorg-x11-server-Xwayland \
    qt6-qtwayland \
    qt5-qtwayland \
    libappindicator-gtk3 \
    wl-clipboard \
    xclip \
    mesa-dri-drivers \
    mesa-vulkan-drivers \
    mesa-libgbm \
    libglvnd-gles \
    libglvnd-egl \
    libglvnd-glx \
    vulkan-loader \
    vulkan-tools \
    glx-utils \
    ffmpeg-free \
    plasma-discover \
    plasma-discover-packagekit \
    plasma-discover-flatpak \
    plasma-discover-kns \
    plasma-discover-notifier \
    flatpak \
    flatpak-kcm \
    fedora-flathub-remote \
    fedora-appstream-metadata \
    dolphin \
    dolphin-plugins \
    kio-extras \
    kio-fuse \
    kio-admin \
    kdegraphics-thumbnailers \
    ffmpegthumbs \
    kf6-kimageformats \
    qt6-qtimageformats \
    kf6-baloo-file \
    kfind \
    keditbookmarks \
    filelight \
    kdnssd \
    udisks2 \
    konsole \
    konsole-part \
    kate \
    kate-plugins \
    kwrite \
    ark \
    spectacle \
    gwenview \
    okular \
    kcalc \
    kcharselect \
    plasma-breeze \
    breeze-icon-theme \
    breeze-cursor-theme \
    kde-gtk-config \
    plasma-lookandfeel-fedora \
    default-fonts-core \
    default-fonts-core-sans \
    default-fonts-core-mono \
    google-noto-sans-fonts \
    google-noto-color-emoji-fonts \
    dbus-broker \
    openssh-server \
    sudo \
    openssl \
    passwd \
    procps-ng \
    which \
    curl \
    ca-certificates \
    tzdata \
    python3 \
    "${CORE_EXTRA_PKGS[@]}"

  if incus exec "$CONTAINER_NAME" -- bash -c 'command -v flatpak >/dev/null 2>&1'; then
    log "Adding Flathub Flatpak remote..."
    retry_cmd "Add Flathub Flatpak remote" \
      incus exec "$CONTAINER_NAME" -- flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  fi

  # >>> BEGIN WORKAROUND: kpipewire-vulkan
  if [[ "$WORKAROUND_KPIPEWIRE_VULKAN" == true ]]; then
    apply_kpipewire_vulkan_workaround "$CONTAINER_NAME"
  fi
  # <<< END WORKAROUND: kpipewire-vulkan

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
  install_browsers "$CONTAINER_NAME"
  install_vscode "$CONTAINER_NAME"
  install_antigravity_app "$CONTAINER_NAME"

  if [[ "$INSTALL_DEV_TOOLS" == true ]]; then
    log "Installing dev & build tools (openssh-clients/ssh-agent, git, fastfetch, htop, Rust, Node.js/npm, uv, conda/mamba, and standard build tools)..."
    retry_cmd "Install dev and build tools" \
      incus exec "$CONTAINER_NAME" -- dnf install -y \
      openssh-clients \
      git \
      fastfetch \
      htop \
      netstat \
      nodejs \
      nodejs-npm \
      uv \
      conda \
      mamba \
      rust \
      cargo \
      clippy \
      rustfmt \
      rust-analyzer \
      rust-src \
      gcc \
      gcc-c++ \
      clang \
      lld \
      make \
      cmake \
      ninja-build \
      meson \
      autoconf \
      automake \
      libtool \
      pkgconf-pkg-config \
      binutils \
      glibc-devel \
      bison \
      flex \
      gdb \
      strace \
      patch \
      diffutils \
      file \
      gettext \
      openssl-devel
  fi

  if [[ "$INSTALL_DOCKER" == true ]]; then
    log "Installing isolated Docker engine (moby-engine, docker-cli, compose, buildx) inside container..."
    retry_cmd "Install isolated Docker engine" \
      incus exec "$CONTAINER_NAME" -- dnf install -y \
      moby-engine \
      docker-cli \
      docker-compose \
      docker-buildx \
      containerd \
      fuse-overlayfs \
      iptables-nft
  fi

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

  detach_rpm_cache "$CONTAINER_NAME"

  configure_container_timezone "$CONTAINER_NAME"

  log "Creating user '${USERNAME}' and preparing home directories..."
  incus exec "$CONTAINER_NAME" -- env USERNAME="$USERNAME" INSTALL_DOCKER="$INSTALL_DOCKER" bash -s <<'REMOTE_EOF'
set -euo pipefail
if ! id -u "$USERNAME" >/dev/null 2>&1; then
  useradd -m -G wheel "$USERNAME"
fi
for grp in video render docker; do
  if getent group "$grp" >/dev/null 2>&1; then
    usermod -aG "$grp" "$USERNAME"
  fi
done
mkdir -p "/home/${USERNAME}/.config/krdp" \
         "/home/${USERNAME}/.config/environment.d" \
         "/home/${USERNAME}/.config/systemd/user/plasma-kwin_wayland.service.d" \
         "/home/${USERNAME}/.config/systemd/user/app-org.kde.krdpserver.service.d" \
         "/home/${USERNAME}/.ssh"
chmod 700 "/home/${USERNAME}/.ssh"
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config" "/home/${USERNAME}/.ssh"
REMOTE_EOF

  install_antigravity_cli "$CONTAINER_NAME" "$USERNAME"
  install_nvm "$CONTAINER_NAME" "$USERNAME"

  log "Setting password and SSH authorized_keys (${#RESOLVED_AUTHORIZED_KEYS[@]} key(s)) for '${USERNAME}'..."
  incus file push "$TMP_USER_PASS_FILE" "${CONTAINER_NAME}/tmp/.setup-user-pass" --mode=0600
  incus file push "$TMP_AUTH_KEYS_FILE" "${CONTAINER_NAME}/home/${USERNAME}/.ssh/authorized_keys" --mode=0600
  rm -f "$TMP_USER_PASS_FILE" "$TMP_AUTH_KEYS_FILE"

  KWIN_OUTPUT_CONFIG_JSON="$(render_kwin_output_config "$WIDTH" "$HEIGHT" "$SCALE")"
  KWALLET_INIT_SCRIPT="$(render_kwallet_init_script)"

  log "Configuring headless KDE Plasma Wayland, KWallet, KRdp (portal mode + PAM auth), hardened sshd, and Docker services..."
  incus exec "$CONTAINER_NAME" -- env \
    CONTAINER_NAME="$CONTAINER_NAME" \
    USERNAME="$USERNAME" \
    WIDTH="$WIDTH" \
    HEIGHT="$HEIGHT" \
    SCALE="$SCALE" \
    KWIN_OUTPUT_CONFIG_JSON="$KWIN_OUTPUT_CONFIG_JSON" \
    KWALLET_INIT_SCRIPT="$KWALLET_INIT_SCRIPT" \
    INSTALL_DOCKER="$INSTALL_DOCKER" \
    INSTALL_CUDA="$INSTALL_CUDA" \
    INSTALL_DEV_TOOLS="$INSTALL_DEV_TOOLS" \
    VAAPI_AMD="$VAAPI_AMD" \
    VAAPI_INTEL="$VAAPI_INTEL" \
    VAAPI_NVIDIA="$VAAPI_NVIDIA" \
    bash -s <<'REMOTE_EOF'
set -euo pipefail

# Set the container user's Linux password from the temporary file, then remove it.
# Keep USER_PASS in memory only long enough to also initialize KDE Wallet below.
USER_PASS="$(tr -d '\r\n' < /tmp/.setup-user-pass)"
rm -f /tmp/.setup-user-pass
printf '%s:%s\n' "$USERNAME" "$USER_PASS" | chpasswd

# Ensure SSH authorized_keys ownership/permissions and configure hardened key-only sshd on port 22
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.ssh"
chmod 700 "/home/${USERNAME}/.ssh"
chmod 600 "/home/${USERNAME}/.ssh/authorized_keys"

mkdir -p /etc/ssh/sshd_config.d
cat <<'EOF' > /etc/ssh/sshd_config.d/10-hardened.conf
Port 22
PermitRootLogin no
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
AuthenticationMethods publickey
EOF
chmod 600 /etc/ssh/sshd_config.d/10-hardened.conf
systemctl enable --now sshd.service
sshd -t

# Enable isolated Docker daemon inside the container
if [[ "$INSTALL_DOCKER" == true ]]; then
  systemctl enable --now docker.service
fi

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

# Expose CUDA PATH/CUDA_HOME inside the Plasma graphical user session
if [[ "$INSTALL_CUDA" == true ]]; then
  cat <<'EOF' > "/home/${USERNAME}/.config/environment.d/cuda.conf"
CUDA_HOME=/usr/local/cuda
PATH=/usr/local/cuda/bin:${PATH}
EOF
fi

# Wire up systemd user ssh-agent, ~/.cargo/bin, and nvm/npm global binaries for graphical and login shells
if [[ "$INSTALL_DEV_TOOLS" == true ]]; then
  mkdir -p "/home/${USERNAME}/.cargo/bin"
  chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.cargo"

  cat <<'EOF' > "/home/${USERNAME}/.config/environment.d/ssh-agent.conf"
SSH_AUTH_SOCK=${SSH_AUTH_SOCK:-${XDG_RUNTIME_DIR}/ssh-agent.socket}
EOF
  cat <<'EOF' > /etc/profile.d/ssh-agent.sh
if [ -z "${SSH_AUTH_SOCK:-}" ] && [ -S "/run/user/$(id -u)/ssh-agent.socket" ]; then
  export SSH_AUTH_SOCK="/run/user/$(id -u)/ssh-agent.socket"
fi
EOF
  chmod 644 /etc/profile.d/ssh-agent.sh

  cat <<'EOF' > "/home/${USERNAME}/.config/environment.d/cargo.conf"
PATH=${HOME}/.cargo/bin:${PATH}
EOF
  cat <<'EOF' > /etc/profile.d/cargo.sh
case ":$PATH:" in
  *":$HOME/.cargo/bin:"*) ;;
  *) export PATH="$HOME/.cargo/bin:$PATH" ;;
esac
EOF
  chmod 644 /etc/profile.d/cargo.sh

  cat <<'EOF' > "/home/${USERNAME}/.config/environment.d/nvm.conf"
NVM_DIR=${HOME}/.nvm
PATH=${HOME}/.nvm/current-bin:${HOME}/.npm-global/bin:${PATH}
EOF
  cat <<'EOF' > /etc/profile.d/nvm.sh
export NVM_DIR="${NVM_DIR:-$HOME/.nvm}"
if [ -s "$NVM_DIR/nvm.sh" ]; then
  . "$NVM_DIR/nvm.sh"
fi
if [ -n "${BASH_VERSION:-}" ] && [ -s "$NVM_DIR/bash_completion" ]; then
  . "$NVM_DIR/bash_completion"
fi
if [ -d "$HOME/.npm-global/bin" ]; then
  case ":$PATH:" in
    *":$HOME/.npm-global/bin:"*) ;;
    *) export PATH="$HOME/.npm-global/bin:$PATH" ;;
  esac
fi
EOF
  chmod 644 /etc/profile.d/nvm.sh
fi

# When only NVIDIA VA-API is present (no Intel/AMD VA-API encoder), point libva at nvidia_drv_video.so
if [[ "$VAAPI_NVIDIA" == true && "$VAAPI_AMD" == false && "$VAAPI_INTEL" == false ]]; then
  cat <<'EOF' > "/home/${USERNAME}/.config/environment.d/vaapi.conf"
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
cat <<'EOF' > "/home/${USERNAME}/.config/kscreenlockerrc"
[Daemon]
Autolock=false
LockOnResume=false
EOF

cat <<'EOF' > "/home/${USERNAME}/.config/powerdevilrc"
[AC][Display]
DimDisplayWhenIdle=false
TurnOffDisplayWhenIdle=false

[AC][SuspendAndShutdown]
AutoSuspendAction=0
EOF

# Disable floating panel and floating applets ("Floating: Disabled") by default
# via a one-time Plasma startup update script so users can still change it later.
mkdir -p /usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates
cat <<'EOF' > /usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js
for (const panel of panels()) {
    panel.floating = false;
    panel.floatingApplets = false;
}
EOF
chmod 644 /usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js

# Configure Dolphin to show hidden files by default across all folders
mkdir -p "/home/${USERNAME}/.local/share/dolphin/view_properties/global"
cat <<'EOF' > "/home/${USERNAME}/.config/dolphinrc"
[General]
GlobalViewProps=true
Version=202
ViewPropsTimestamp=2025,1,1,0,0,0
EOF

cat <<'EOF' > "/home/${USERNAME}/.local/share/dolphin/view_properties/global/.directory"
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
    cat <<EOF > "/home/${USERNAME}/.config/kicker-extra-favoritesrc"
[General]
Append=${KICKER_APPEND_FAVORITES[*]}
EOF
  )
fi

# Opt out of Fedora's default Firefox bookmarks (Fedora Docs, Fedora Magazine, etc.)
# and Fedora Start Page homepage/pinned new-tab tile via Firefox Enterprise Policies.
# Status="default" keeps homepage/new-tab editable by the user and survives RPM upgrades.
mkdir -p /etc/firefox/policies
cat <<'EOF' > /etc/firefox/policies/policies.json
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
cat <<EOF > "/home/${USERNAME}/.config/systemd/user/plasma-kwin_wayland.service.d/headless.conf"
[Service]
ExecStart=
ExecStart=/usr/bin/kwin_wayland_wrapper --xwayland --virtual --width ${WIDTH} --height ${HEIGHT} --no-lockscreen
EOF

printf '%s\n' "$KWIN_OUTPUT_CONFIG_JSON" > "/home/${USERNAME}/.config/kwinoutputconfig.json"

# Allow the container desktop user to reboot/power off the container from the
# headless Plasma session (which runs under a lingering systemd --user manager
# with no active logind seat session, so polkit would otherwise challenge and
# reject non-interactive plasma-shutdown / unprivileged systemctl reboot calls).
mkdir -p /etc/polkit-1/rules.d
cat <<EOF > /etc/polkit-1/rules.d/50-container-power.rules
polkit.addRule(function(action, subject) {
    if (subject.user === "${USERNAME}" &&
        (action.id === "org.freedesktop.login1.reboot" ||
         action.id === "org.freedesktop.login1.reboot-multiple-sessions" ||
         action.id === "org.freedesktop.login1.reboot-ignore-inhibit" ||
         action.id === "org.freedesktop.login1.power-off" ||
         action.id === "org.freedesktop.login1.power-off-multiple-sessions" ||
         action.id === "org.freedesktop.login1.power-off-ignore-inhibit" ||
         action.id === "org.freedesktop.login1.halt" ||
         action.id === "org.freedesktop.login1.halt-multiple-sessions" ||
         action.id === "org.freedesktop.login1.halt-ignore-inhibit" ||
         action.id === "org.freedesktop.login1.set-wall-message")) {
        return polkit.Result.YES;
    }
});
EOF
chmod 644 /etc/polkit-1/rules.d/50-container-power.rules

# Allow the container desktop admin user (in wheel) to manage Flatpak and PackageKit
# software from CLI and KDE Discover in the headless lingering session (where there is
# no active local logind seat session for polkit's subject.active/subject.local checks
# or polkit-kde-authentication-agent-1, which would otherwise reject Flatpak Deploy and
# Discover installs with "Flatpak system operation Deploy not allowed for user").
cat <<EOF > /etc/polkit-1/rules.d/50-container-software.rules
polkit.addRule(function(action, subject) {
    if (subject.user === "${USERNAME}" && subject.isInGroup("wheel") &&
        ((action.id.indexOf("org.freedesktop.Flatpak.") === 0 &&
          action.id !== "org.freedesktop.Flatpak.override-parental-controls") ||
         action.id.indexOf("org.freedesktop.packagekit.") === 0)) {
        return polkit.Result.YES;
    }
});
EOF
chmod 644 /etc/polkit-1/rules.d/50-container-software.rules

# Systemd user service that starts the KDE Plasma Wayland session on container boot.
# Restart=always ensures logging out of Plasma cleanly restarts the headless session
# and KRdp (like returning to a display manager) instead of leaving port 3389 dead.
cat <<'EOF' > "/home/${USERNAME}/.config/systemd/user/plasma-headless-session.service"
[Unit]
Description=Headless KDE Plasma Wayland Session
After=dbus.service pipewire.service wireplumber.service
StartLimitIntervalSec=0

[Service]
Type=simple
Environment=XDG_SESSION_TYPE=wayland
Environment=XDG_CURRENT_DESKTOP=KDE
Environment=KDE_SESSION_VERSION=6
Environment=DESKTOP_SESSION=plasma
Environment=QT_QPA_PLATFORM=wayland
ExecStart=/usr/bin/startplasma-wayland
Restart=always
RestartSec=3

[Install]
WantedBy=default.target
EOF

# Configure KRdp to authenticate the container user via PAM (SystemUserEnabled=true)
# so no password is stored on disk or passed on the krdpserver command line.
cat <<EOF > "/home/${USERNAME}/.config/krdpserverrc"
[General]
Autostart=true
Certificate=/home/${USERNAME}/.config/krdp/tls.crt
CertificateKey=/home/${USERNAME}/.config/krdp/tls.key
ExclusiveMode=false
ListenPort=3389
SystemUserEnabled=true
EOF

# Drop-in on Fedora's packaged app-org.kde.krdpserver.service so xdg-desktop-portal
# derives app_id="org.kde.krdpserver" from the cgroup and bypasses the consent prompt
# via PermissionStore pre-authorization. Ordering after graphical-session.target and
# pulling in the portal services ensures portals are ready before KRdp accepts clients
# and that KRdp stops cleanly before portals tear down on logout. NoNewPrivileges=false
# ensures pam_unix can invoke setuid-root unix_chkpwd to verify the user's password.
cat <<'EOF' > "/home/${USERNAME}/.config/systemd/user/app-org.kde.krdpserver.service.d/headless.conf"
[Unit]
Wants=xdg-desktop-portal.service plasma-xdg-desktop-portal-kde.service
After=plasma-workspace.target graphical-session.target plasma-kwin_wayland.service xdg-desktop-portal.service plasma-xdg-desktop-portal-kde.service pipewire.service wireplumber.service
PartOf=graphical-session.target
StartLimitIntervalSec=0

[Service]
NoNewPrivileges=false
ExecStartPre=/usr/bin/busctl --user call \
  org.freedesktop.impl.portal.PermissionStore \
  /org/freedesktop/impl/portal/PermissionStore \
  org.freedesktop.impl.portal.PermissionStore \
  SetPermission sbssas \
  kde-authorized true remote-desktop org.kde.krdpserver 1 yes
Restart=always
RestartSec=3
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
printf '%s\n' "$KWALLET_INIT_SCRIPT" >"$KWALLET_INIT_PY"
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
REMOTE_EOF

  if [[ -n "$PROXY_RDP_HOST_PORT" ]]; then
    log "Exposing RDP on host ${LISTEN_ADDRESS}:${PROXY_RDP_HOST_PORT} -> container:3389 via Incus proxy device..."
    incus config device add "$CONTAINER_NAME" rdp proxy \
      "listen=tcp:${LISTEN_ADDRESS}:${PROXY_RDP_HOST_PORT}" \
      "connect=tcp:127.0.0.1:3389"
  fi

  if [[ -n "$PROXY_SSH_HOST_PORT" ]]; then
    log "Exposing SSH on host ${LISTEN_ADDRESS}:${PROXY_SSH_HOST_PORT} -> container:22 via Incus proxy device..."
    incus config device add "$CONTAINER_NAME" ssh proxy \
      "listen=tcp:${LISTEN_ADDRESS}:${PROXY_SSH_HOST_PORT}" \
      "connect=tcp:127.0.0.1:22"
  fi

  log "Waiting for sshd (port 22) and KRdp server (port 3389) to listen inside container..."
  SSH_READY=false
  for _ in $(seq 1 15); do
    if incus exec "$CONTAINER_NAME" -- bash -c "ss -tln | grep -q ':22 '" >/dev/null 2>&1; then
      SSH_READY=true
      break
    fi
    sleep 1
  done
  [[ "$SSH_READY" == true ]] || warn "sshd is not listening on port 22 yet. Check logs with: incus exec ${CONTAINER_NAME} -- journalctl -u sshd.service"

  RDP_READY=false
  for _ in $(seq 1 30); do
    if incus exec "$CONTAINER_NAME" -- bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1; then
      RDP_READY=true
      break
    fi
    sleep 1
  done
  [[ "$RDP_READY" == true ]] || warn "KRdp server is not listening on port 3389 yet. Check logs with: incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'journalctl --user -u app-org.kde.krdpserver.service'"

  CONTAINER_IP="$(incus exec "$CONTAINER_NAME" -- bash -c "ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if (\$i==\"src\") {print \$(i+1); exit}}'" 2>/dev/null || true)"
  CONTAINER_IP="${CONTAINER_IP:-<container-ip>}"

  if [[ -n "$PROXY_RDP_HOST_PORT" ]]; then
    RDP_PROXY_SUMMARY="${LISTEN_ADDRESS}:${PROXY_RDP_HOST_PORT} -> container:3389"
    RDP_CONNECT_TARGET="127.0.0.1:${PROXY_RDP_HOST_PORT}"
    RDP_REMOTE_TARGET="<host-ip>:${PROXY_RDP_HOST_PORT}"
  else
    RDP_PROXY_SUMMARY="none (container port 3389 only; pass --proxy-rdp-host-port to expose on host)"
    RDP_CONNECT_TARGET="${CONTAINER_IP}:3389"
    RDP_REMOTE_TARGET="${CONTAINER_IP}:3389"
  fi

  if [[ -n "$PROXY_SSH_HOST_PORT" ]]; then
    SSH_PROXY_SUMMARY="${LISTEN_ADDRESS}:${PROXY_SSH_HOST_PORT} -> container:22"
    SSH_CONNECT_CMD="ssh -p ${PROXY_SSH_HOST_PORT} ${USERNAME}@127.0.0.1"
  else
    SSH_PROXY_SUMMARY="none (container port 22 only; pass --proxy-ssh-host-port to expose on host)"
    SSH_CONNECT_CMD="ssh ${USERNAME}@${CONTAINER_IP}"
  fi

  if [[ "$WORKAROUND_KPIPEWIRE_VULKAN" == true ]]; then
    if [[ "$RESOLVED_KPIPEWIRE_SOURCE_MODE" == "local" ]]; then
      KPIPEWIRE_VK_SUMMARY="true (local: ${RESOLVED_KPIPEWIRE_LOCAL_DIR}, FFmpeg-git: ${KPIPEWIRE_VULKAN_FFMPEG_PREFIX})"
    else
      KPIPEWIRE_VK_SUMMARY="true (${RESOLVED_KPIPEWIRE_GIT_REPO} @ ${RESOLVED_KPIPEWIRE_GIT_BRANCH}${RESOLVED_KPIPEWIRE_GIT_SUBDIR:+/${RESOLVED_KPIPEWIRE_GIT_SUBDIR}}, FFmpeg-git: ${KPIPEWIRE_VULKAN_FFMPEG_PREFIX})"
    fi
  else
    KPIPEWIRE_VK_SUMMARY="false"
  fi

  if [[ "$HOST_TIMEZONE" == true ]]; then
    if [[ -n "$RESOLVED_HOST_TIMEZONE" ]]; then
      TIMEZONE_SUMMARY="${RESOLVED_HOST_TIMEZONE} (synced from host)"
    else
      TIMEZONE_SUMMARY="container default (host timezone not detected)"
    fi
  else
    TIMEZONE_SUMMARY="container default (--no-host-timezone)"
  fi

  cat <<EOF

====================================================================
Fedora KDE Plasma Wayland RDP container is ready!
====================================================================
  Container name : ${CONTAINER_NAME}
  Container IP   : ${CONTAINER_IP}
  Username       : ${USERNAME}
  Timezone       : ${TIMEZONE_SUMMARY}
  RDP auth       : Linux user password via PAM (SystemUserEnabled=true; TLS, no NLA)
  SSH auth       : Public key only, root login disabled (${#RESOLVED_AUTHORIZED_KEYS[@]} key(s) installed)
  Resolution     : ${WIDTH}x${HEIGHT} (scale ${SCALE}) + dynamic RDP resize
  RDP service    : container:3389 (host proxy: ${RDP_PROXY_SUMMARY})
  SSH service    : container:22   (host proxy: ${SSH_PROXY_SUMMARY})
  Resource limits: cpu=${CPU_LIMIT:-unlimited}, memory=${MEMORY_LIMIT:-unlimited}, memlock=${RESOLVED_MEMLOCK_LIMIT:-default}, storage=${STORAGE_LIMIT:-unlimited}
  Network egress : $([[ "$EGRESS_ONLY" == true ]] && printf 'public-only (ACL: %s)' "$EGRESS_ONLY_ACL_NAME" || printf 'unrestricted')
  GPU devices    : ${#RESOLVED_GPU_DEVICES[@]} attached (NVIDIA runtime: ${NVIDIA_ENABLED})
  VA-API         : ${VAAPI_SUMMARY}
  Docker         : ${INSTALL_DOCKER} (isolated daemon inside container)
  CUDA toolkit   : ${INSTALL_CUDA}
  Dev tools      : ${INSTALL_DEV_TOOLS} (ssh-agent, git, fastfetch, htop, Rust, Node.js/npm/nvm, uv, conda/mamba, C/C++ build tools)
  VS Code        : ${INSTALL_VSCODE}
  Antigravity    : ${INSTALL_ANTIGRAVITY}
  Browsers       : ${INSTALL_BROWSERS} (Chromium, Firefox, Google Chrome on x86_64)
  Nonfree FFmpeg : ${INSTALL_NONFREE_FFMPEG} (RPM Fusion full ffmpeg + codecs)
  Incus #4543 WA : ${WORKAROUND_INCUS_4543_APPLIED} (mode: ${WORKAROUND_INCUS_4543})
  KPipeWire Vk WA: ${KPIPEWIRE_VK_SUMMARY}
  RPM cache      : $([[ "$RPM_CACHE" == true ]] && printf '%s (detached after setup)' "$RESOLVED_RPM_CACHE_DIR" || printf 'disabled')

Connect examples:
  # SSH (key-based auth):
  ${SSH_CONNECT_CMD}

  # FreeRDP (prompts for password before connecting over TLS; dynamic window resizing):
  xfreerdp /v:${RDP_CONNECT_TARGET} /u:${USERNAME} /from-stdin:force /dynamic-resolution /cert:tofu

  # If your local FreeRDP build lacks an OpenH264 decoder, add /gfx:progressive:
  xfreerdp /v:${RDP_CONNECT_TARGET} /u:${USERNAME} /from-stdin:force /dynamic-resolution /gfx:progressive /cert:tofu

  # Remmina / KRDC / Windows Remote Desktop (mstsc):
  Connect to ${RDP_REMOTE_TARGET} with username '${USERNAME}' and your Linux user
  password (enable dynamic resolution for automatic window resizing).
  Note: PAM auth disables NLA, so Windows mstsc requires credentials to be entered/saved
  ahead of time before connecting.

Quick checks inside the container:
  incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'vulkaninfo --summary'
  incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'docker run --rm hello-world'
  incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'nvcc --version'
====================================================================
EOF
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  main "$@"
fi
