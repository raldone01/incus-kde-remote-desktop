#!/usr/bin/env bash
set -euo pipefail

# Setup a Fedora Incus container running a headless KDE Plasma Wayland session
# exposed over RDP (port 3389 by default) via KRdp with dynamic window resizing,
# isolated Docker, Vulkan GPU passthrough, optional NVIDIA GPU + CUDA support,
# and removable workarounds for lxc/incus#4543 and KRdp fractional scaling.

CONTAINER_NAME="${CONTAINER_NAME:-fedora-kde-rdp}"
USERNAME="${USERNAME:-kdeuser}"
RESOLUTION="${RESOLUTION:-hd}"
SCALE="${SCALE:-1}"
RDP_PORT="${RDP_PORT:-3389}"
LISTEN_ADDRESS="${LISTEN_ADDRESS:-0.0.0.0}"
FEDORA_VERSION="${FEDORA_VERSION:-45}"
PASSWORD_FILE_REL="${PASSWORD_FILE_REL:-.config/krdp/password.txt}"
INSTALL_DOCKER="${INSTALL_DOCKER:-true}"
INSTALL_CUDA="${INSTALL_CUDA:-true}"
GPU_SPEC="${GPU_SPEC:-all}"
GPU_SPECS=()
KRDP_BIN="/usr/bin/krdpserver"
# >>> BEGIN WORKAROUND: lxc/incus#4543 (https://github.com/lxc/incus/issues/4543)
WORKAROUND_INCUS_4543="${WORKAROUND_INCUS_4543:-false}"
# <<< END WORKAROUND: lxc/incus#4543
# >>> BEGIN WORKAROUND: krdp-fractional-scaling (https://gist.github.com/oldregime/ea93872c269566ac6efda246db851b55)
WORKAROUND_KRDP_FRACTIONAL_SCALING="${WORKAROUND_KRDP_FRACTIONAL_SCALING:-true}"
# <<< END WORKAROUND: krdp-fractional-scaling
RECREATE=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [options]

Create and configure a Fedora Incus container running a KDE Plasma Wayland
desktop exposed over RDP (KRdp) with dynamic window resizing, isolated Docker,
Vulkan GPU passthrough, and NVIDIA GPU + CUDA support.

Options:
  -n, --name <name>             Incus container name (default: ${CONTAINER_NAME})
  -u, --user <username>         Linux & RDP username inside container (default: ${USERNAME})
  -r, --resolution <preset>     Initial display resolution: hd (1920x1080),
                                4k (3840x2160), or WIDTHxHEIGHT (default: ${RESOLUTION})
  -s, --scale <factor>          Wayland display scale factor (default: ${SCALE})
  -p, --port <port>             Host TCP port to expose RDP on (default: ${RDP_PORT})
  -l, --listen-address <addr>   Host bind address for RDP proxy (default: ${LISTEN_ADDRESS})
      --gpu <spec>              GPU passthrough specification (repeatable; default: all):
                                  all            Pass through all physical host GPUs
                                  nvidia         Pass through all NVIDIA GPUs (enables nvidia.runtime)
                                  nvidia:<sel>   Pass through a specific NVIDIA GPU by index (0, 1, ...),
                                                 PCI address (0000:01:00.0 / 01:00.0), or UUID (GPU-...)
                                  pci:<addr>     Pass through GPU at PCI address (e.g. pci:0000:00:04.0)
                                  id:<N>         Pass through DRM card ID (e.g. id:0, id:1)
                                  none           Disable GPU passthrough
      --no-gpu                  Alias for --gpu none
      --no-docker               Skip installing isolated Docker inside the container
      --no-cuda                 Skip installing NVIDIA CUDA toolkit inside the container
      --workaround-incus-4543   Work around lxc/incus#4543 by attaching unix-char devices for
                                NVIDIA non-card nodes (nvidiactl, nvidia-uvm, ...) so Incus
                                dynamically emits cgroup2 devices.allow across host reboots
      --no-workaround-krdp-fractional-scaling
                                Use stock Fedora krdp instead of building a locally patched copy
                                with the fractional-scaling pointer-offset fix
      --fedora-version <ver>    Fedora image version from images: remote (default: ${FEDORA_VERSION})
      --recreate                Delete existing container with the same name first
  -h, --help                    Show this help message

Environment variables:
  CONTAINER_NAME, USERNAME, RESOLUTION, SCALE, RDP_PORT, LISTEN_ADDRESS,
  FEDORA_VERSION, GPU_SPEC, INSTALL_DOCKER, INSTALL_CUDA, WORKAROUND_INCUS_4543,
  WORKAROUND_KRDP_FRACTIONAL_SCALING, RDP_PASSWORD (if unset, prompts interactively).

Examples:
  $(basename "$0") -n work-kde -u alice -r hd
  $(basename "$0") -n design-4k -u bob -r 4k -s 1.5
  $(basename "$0") -n ml-box -u dev -r 4k --gpu nvidia:0 --workaround-incus-4543
  $(basename "$0") -n dual-gpu -u dev --gpu pci:0000:00:04.0 --gpu nvidia:0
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

is_nvidia_vendor_file() {
  local vendor_file="$1"
  [[ -r "$vendor_file" ]] && [[ "$(tr '[:upper:]' '[:lower:]' < "$vendor_file")" == "0x10de" ]]
}

list_host_nvidia_pcis() {
  local dev
  for dev in /sys/bus/pci/devices/*; do
    [[ -r "${dev}/class" ]] || continue
    if is_nvidia_vendor_file "${dev}/vendor" && [[ "$(tr '[:upper:]' '[:lower:]' < "${dev}/class")" == 0x03* ]]; then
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
    pci="$(query_nvidia_smi_pci uuid "$sel")" \
      || err "NVIDIA GPU UUID '${sel}' not found via nvidia-smi."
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
    (( ${#nv_pcis[@]} > sel )) \
      || err "NVIDIA GPU index '${sel}' not found on host (found ${#nv_pcis[@]} NVIDIA GPU(s))."
    printf '%s\n' "${nv_pcis[$sel]}"
    return 0
  fi

  err "Invalid NVIDIA GPU selector '${sel}'. Use an index (0, 1, ...), PCI address (0000:01:00.0), or UUID (GPU-...)."
}

add_gpu_device() {
  local args="$1" is_nv="${2:-false}"
  RESOLVED_GPU_DEVICES+=("$args")
  if [[ "$is_nv" == true ]]; then
    NVIDIA_ENABLED=true
  fi
}

add_pci_gpu() {
  local raw="$1" force_nv="${2:-false}" pci is_nv="$force_nv"
  pci="$(normalize_pci_addr "$raw")" || err "Invalid PCI address '${raw}'."
  [[ -d "/sys/bus/pci/devices/${pci}" ]] || err "PCI GPU device '${pci}' not found on host."
  if is_nvidia_vendor_file "/sys/bus/pci/devices/${pci}/vendor"; then
    is_nv=true
  fi
  add_gpu_device "gputype=physical pci=${pci} mode=0666" "$is_nv"
}

add_drm_gpu() {
  local drm_id="$1" is_nv=false
  [[ "$drm_id" =~ ^[0-9]+$ ]] || err "Invalid DRM card ID '${drm_id}'."
  if is_nvidia_vendor_file "/sys/class/drm/card${drm_id}/device/vendor"; then
    is_nv=true
  fi
  add_gpu_device "gputype=physical id=${drm_id} mode=0666" "$is_nv"
}

resolve_gpu_specs() {
  RESOLVED_GPU_DEVICES=()
  NVIDIA_ENABLED=false

  local spec spec_lc nv_sel nv_pci
  for spec in "${GPU_SPECS[@]}"; do
    spec_lc="${spec,,}"
    case "$spec_lc" in
      none)
        RESOLVED_GPU_DEVICES=()
        NVIDIA_ENABLED=false
        ;;
      all)
        if host_has_nvidia_gpu; then
          add_gpu_device "gputype=physical mode=0666" true
        elif [[ -d /dev/dri ]]; then
          add_gpu_device "gputype=physical mode=0666" false
        else
          warn "No host GPU (/dev/dri or NVIDIA) detected; skipping GPU passthrough."
        fi
        ;;
      nvidia)
        host_has_nvidia_gpu || err "No NVIDIA GPU detected on this host (--gpu nvidia)."
        add_gpu_device "gputype=physical vendorid=10de mode=0666" true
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

# >>> BEGIN WORKAROUND: lxc/incus#4543 (https://github.com/lxc/incus/issues/4543)
# Remove this function (along with WORKAROUND_INCUS_4543 option/flag/call site)
# once your host Incus includes the upstream fix for cgroup2 devices.allow rules
# on hook-mounted NVIDIA non-card device nodes (nvidiactl, nvidia-uvm, etc.).
apply_incus_issue_4543_workaround() {
  local ct="$1"

  if [[ "$NVIDIA_ENABLED" != true ]]; then
    log "Workaround lxc/incus#4543 skipped: nvidia.runtime is not enabled for this container."
    return 0
  fi

  # Attach non-card NVIDIA char devices via Incus unix-char (with non-colliding
  # container paths and required=false). On every container start (including after
  # host reboots when dynamic majors like nvidia-uvm change), Incus stat()s each
  # host node and dynamically generates the matching cgroup2 devices.allow rule,
  # while nvidia.runtime=true continues mounting the real /dev/nvidia* paths.
  local -A nv_nodes=(
    [nvidiactl]="/dev/nvidiactl"
    [nvidia-uvm]="/dev/nvidia-uvm"
    [nvidia-uvm-tools]="/dev/nvidia-uvm-tools"
    [nvidia-modeset]="/dev/nvidia-modeset"
    [nvidia-cap1]="/dev/nvidia-caps/nvidia-cap1"
    [nvidia-cap2]="/dev/nvidia-caps/nvidia-cap2"
  )

  # Also include any additional /dev/nvidia-caps/nvidia-cap* nodes currently on the host
  local cap_dev cap_name
  for cap_dev in /dev/nvidia-caps/nvidia-cap*; do
    [[ -c "$cap_dev" ]] || continue
    cap_name="$(basename "$cap_dev")"
    nv_nodes["$cap_name"]="$cap_dev"
  done

  if [[ ! -c /dev/nvidia-uvm ]]; then
    warn "Workaround lxc/incus#4543: /dev/nvidia-uvm does not exist on the host yet. Load nvidia_uvm (e.g. 'sudo nvidia-modprobe -u -c=0') before starting CUDA workloads; consider running nvidia-modprobe on host boot before incus-startup.service."
  fi

  log "Applying workaround for lxc/incus#4543 (attaching dynamic unix-char devices for NVIDIA non-card nodes)..."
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
}
# <<< END WORKAROUND: lxc/incus#4543

# >>> BEGIN WORKAROUND: krdp-fractional-scaling (https://gist.github.com/oldregime/ea93872c269566ac6efda246db851b55)
# Remove this function (along with WORKAROUND_KRDP_FRACTIONAL_SCALING option/flags/call site)
# once Fedora ships a KRdp release that sets d->mappingId in PlasmaScreencastV1Session::start()
# including the createWorkspaceStream() branch (primary screen mapping).
apply_krdp_fractional_scaling_workaround() {
  local ct="$1"

  log "Applying KRdp fractional scaling workaround (building patched local krdpserver in /usr/local)..."
  incus exec "$ct" -- bash -s <<'REMOTE_EOF'
set -euo pipefail

KRDP_VER="$(rpm -q --qf '%{VERSION}' krdp)"
echo "Installed Fedora krdp version: ${KRDP_VER}"

# Install build tools and KRdp build dependencies from Fedora repos
dnf install -y git cmake ninja-build gcc-c++ python3
dnf builddep -y --enablerepo=fedora-source,updates-source krdp

BUILD_DIR="/tmp/krdp-build"
rm -rf "$BUILD_DIR"
mkdir -p "$BUILD_DIR"

if git clone --depth 1 --branch "v${KRDP_VER}" https://invent.kde.org/plasma/krdp.git "${BUILD_DIR}/src" 2>/dev/null; then
  echo "Cloned krdp tag v${KRDP_VER}"
else
  echo "Tag v${KRDP_VER} not found; cloning Plasma/6.8 branch"
  git clone --depth 1 --branch "Plasma/6.8" https://invent.kde.org/plasma/krdp.git "${BUILD_DIR}/src"
fi

python3 - "${BUILD_DIR}/src/src/PlasmaScreencastV1Session.cpp" <<'PYEOF'
import pathlib, sys

path = pathlib.Path(sys.argv[1])
src = path.read_text()

# 1. Ensure <QScreen> is included for qApp->primaryScreen()->name()
if "#include <QScreen>" not in src:
    assert "#include <QGuiApplication>" in src, "Expected #include <QGuiApplication>"
    src = src.replace("#include <QGuiApplication>", "#include <QGuiApplication>\n#include <QScreen>", 1)

# 2. Ensure Private has QString mappingId;
if "QString mappingId;" not in src:
    target = "    int eisCookie = 0;\n};"
    assert target in src, "Expected eisCookie field in PlasmaScreencastV1Session::Private"
    src = src.replace(
        target,
        "    int eisCookie = 0;\n"
        "    // Name of the streamed output, KWin uses it to map absolute pointer positions\n"
        "    QString mappingId;\n"
        "};",
        1,
    )

# 3. Ensure virtualMonitor() sets mappingId
vm_call = "d->request.reset(d->m_screencasting.createVirtualMonitorStream(vm->name, vm->size, vm->dpr, Screencasting::Metadata));"
assert vm_call in src, "Expected createVirtualMonitorStream call"
if 'd->mappingId = "Virtual-"_L1 + vm->name;' not in src:
    src = src.replace(
        vm_call,
        vm_call + '\n        d->mappingId = "Virtual-"_L1 + vm->name;',
        1,
    )

# 4. Ensure activeStream() sets mappingId
out_call = "d->request.reset(d->m_screencasting.createOutputStream(screen, Screencasting::Metadata));"
assert out_call in src, "Expected createOutputStream call"
if "d->mappingId = screen->name();" not in src:
    src = src.replace(
        out_call,
        out_call + "\n        d->mappingId = screen->name();",
        1,
    )

# 5. Apply gist workaround: set mappingId to primary screen in createWorkspaceStream()
ws_call = "d->request.reset(d->m_screencasting.createWorkspaceStream(Screencasting::Metadata));"
assert ws_call in src, "Expected createWorkspaceStream call"
if "qApp->primaryScreen()" not in src:
    src = src.replace(
        ws_call,
        ws_call
        + "\n        if (auto primary = qApp->primaryScreen()) {\n"
        + "            d->mappingId = primary->name();\n"
        + "        }",
        1,
    )

# 6. Pass d->mappingId into EiConnection::sendEvent()
if "d->eiConnection->sendEvent(event, size(), {});" in src:
    src = src.replace(
        "d->eiConnection->sendEvent(event, size(), {});",
        "d->eiConnection->sendEvent(event, size(), d->mappingId);",
        1,
    )

assert "d->eiConnection->sendEvent(event, size(), d->mappingId);" in src, "sendEvent not patched"
assert "qApp->primaryScreen()" in src, "primaryScreen mappingId not patched"

path.write_text(src)
print("Patched", path)
PYEOF

cmake -G Ninja \
  -S "${BUILD_DIR}/src" \
  -B "${BUILD_DIR}/build" \
  -DCMAKE_INSTALL_PREFIX=/usr/local \
  -DCMAKE_BUILD_TYPE=Release \
  -DBUILD_TESTING=OFF \
  -DBUILD_EXAMPLES=OFF

cmake --build "${BUILD_DIR}/build" -j"$(nproc)"
cmake --install "${BUILD_DIR}/build"

cat <<'EOF' > /etc/ld.so.conf.d/krdp-local.conf
/usr/local/lib64
EOF
ldconfig

rm -rf "$BUILD_DIR"
REMOTE_EOF

  KRDP_BIN="/usr/local/bin/krdpserver"
}
# <<< END WORKAROUND: krdp-fractional-scaling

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
    --gpu)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      IFS=',' read -r -a _split_specs <<< "$2"
      GPU_SPECS+=("${_split_specs[@]}")
      shift 2
      ;;
    --no-gpu)
      GPU_SPECS=("none")
      shift
      ;;
    --no-docker)
      INSTALL_DOCKER=false
      shift
      ;;
    --no-cuda)
      INSTALL_CUDA=false
      shift
      ;;
    # >>> BEGIN WORKAROUND: lxc/incus#4543
    --workaround-incus-4543)
      WORKAROUND_INCUS_4543=true
      shift
      ;;
    # <<< END WORKAROUND: lxc/incus#4543
    # >>> BEGIN WORKAROUND: krdp-fractional-scaling
    --workaround-krdp-fractional-scaling)
      WORKAROUND_KRDP_FRACTIONAL_SCALING=true
      shift
      ;;
    --no-workaround-krdp-fractional-scaling)
      WORKAROUND_KRDP_FRACTIONAL_SCALING=false
      shift
      ;;
    # <<< END WORKAROUND: krdp-fractional-scaling
    --fedora-version)
      [[ $# -ge 2 ]] || err "Missing value for $1"
      FEDORA_VERSION="$2"
      shift 2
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

# Default GPU spec from env if no --gpu flag was passed
if [[ ${#GPU_SPECS[@]} -eq 0 ]]; then
  IFS=',' read -r -a GPU_SPECS <<< "$GPU_SPEC"
fi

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

# Resolve GPU specifications up-front before creating the container so invalid specs fail fast
resolve_gpu_specs

if [[ "$NVIDIA_ENABLED" == true ]]; then
  if ! command -v nvidia-container-cli >/dev/null 2>&1; then
    warn "'nvidia-container-cli' was not found on the host. Incus nvidia.runtime=true requires libnvidia-container / nvidia-container-toolkit on the host to inject host NVIDIA driver libraries."
  fi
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

log "Initializing Fedora ${FEDORA_VERSION} container '${CONTAINER_NAME}'..."
incus init "images:fedora/${FEDORA_VERSION}" "$CONTAINER_NAME"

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
fi

# >>> BEGIN WORKAROUND: lxc/incus#4543
if [[ "$WORKAROUND_INCUS_4543" == true ]]; then
  apply_incus_issue_4543_workaround "$CONTAINER_NAME"
fi
# <<< END WORKAROUND: lxc/incus#4543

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

log "Installing KDE Plasma Wayland, KRdp, PipeWire, Vulkan, and desktop essentials (this may take a few minutes)..."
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
  mesa-vulkan-drivers \
  mesa-libgbm \
  libglvnd-gles \
  libglvnd-egl \
  libglvnd-glx \
  vulkan-loader \
  vulkan-tools \
  glx-utils \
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
  which \
  curl \
  ca-certificates

# >>> BEGIN WORKAROUND: krdp-fractional-scaling
if [[ "$WORKAROUND_KRDP_FRACTIONAL_SCALING" == true ]]; then
  apply_krdp_fractional_scaling_workaround "$CONTAINER_NAME"
fi
# <<< END WORKAROUND: krdp-fractional-scaling

if [[ "$INSTALL_DOCKER" == true ]]; then
  log "Installing isolated Docker engine (moby-engine, docker-cli, compose, buildx) inside container..."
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
  incus exec "$CONTAINER_NAME" -- env FEDORA_VERSION="$FEDORA_VERSION" INSTALL_DOCKER="$INSTALL_DOCKER" NVIDIA_ENABLED="$NVIDIA_ENABLED" bash -s <<'REMOTE_EOF'
set -euo pipefail

ARCH="$(uname -m)"
SELECTED_REPO_VER=""
for ver in $(seq "$FEDORA_VERSION" -1 40); do
  REPO_URL="https://developer.download.nvidia.com/compute/cuda/repos/fedora${ver}/${ARCH}/cuda-fedora${ver}.repo"
  if curl -fsI "$REPO_URL" >/dev/null 2>&1; then
    curl -fsSL "$REPO_URL" -o /etc/yum.repos.d/cuda-fedora.repo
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

# Install cuda-toolkit (NOT the 'cuda' metapackage) so container CUDA libraries/nvcc do not
# install host kernel nvidia-driver RPMs that conflict with Incus nvidia.runtime=true.
dnf install -y gcc-c++ make cuda-toolkit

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

# Install NVIDIA Container Toolkit inside the container so nested Docker can use --gpus all
if [[ "$INSTALL_DOCKER" == true ]]; then
  curl -fsSL https://nvidia.github.io/libnvidia-container/stable/rpm/nvidia-container-toolkit.repo \
    -o /etc/yum.repos.d/nvidia-container-toolkit.repo
  dnf install -y nvidia-container-toolkit
  nvidia-ctk runtime configure --runtime=docker
  # Unprivileged nested containers cannot modify device cgroups inside Docker
  if [[ -f /etc/nvidia-container-runtime/config.toml ]]; then
    sed -i 's/^[#[:space:]]*no-cgroups[[:space:]]*=.*/no-cgroups = true/' /etc/nvidia-container-runtime/config.toml
    grep -q '^no-cgroups = true' /etc/nvidia-container-runtime/config.toml || \
      sed -i '/^\[nvidia-container-cli\]/a no-cgroups = true' /etc/nvidia-container-runtime/config.toml
  fi
fi
REMOTE_EOF
fi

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
         "/home/${USERNAME}/.local/bin"
chown -R "${USERNAME}:${USERNAME}" "/home/${USERNAME}/.config" "/home/${USERNAME}/.local"
REMOTE_EOF

log "Storing RDP password in container at '${PASSWORD_FILE}'..."
incus file push "$TMP_PASS_FILE" "${CONTAINER_NAME}${PASSWORD_FILE}" --mode=0600
rm -f "$TMP_PASS_FILE"

log "Configuring headless KDE Plasma Wayland, KRdp, and Docker services..."
incus exec "$CONTAINER_NAME" -- env \
  CONTAINER_NAME="$CONTAINER_NAME" \
  USERNAME="$USERNAME" \
  PASSWORD_FILE="$PASSWORD_FILE" \
  WIDTH="$WIDTH" \
  HEIGHT="$HEIGHT" \
  SCALE="$SCALE" \
  INSTALL_DOCKER="$INSTALL_DOCKER" \
  INSTALL_CUDA="$INSTALL_CUDA" \
  KRDP_BIN="$KRDP_BIN" \
  bash -s <<'REMOTE_EOF'
set -euo pipefail

chown "${USERNAME}:${USERNAME}" "$PASSWORD_FILE"
chmod 600 "$PASSWORD_FILE"

# Also set the container user's Linux password to match so sudo/desktop auth works
RDP_PASS="$(tr -d '\r\n' < "$PASSWORD_FILE")"
printf '%s:%s\n' "$USERNAME" "$RDP_PASS" | chpasswd
unset RDP_PASS

# Enable isolated Docker daemon inside the container
if [[ "$INSTALL_DOCKER" == true ]]; then
  systemctl enable --now docker.service
fi

# Expose CUDA PATH/CUDA_HOME inside the Plasma graphical user session
if [[ "$INSTALL_CUDA" == true ]]; then
  cat <<'EOF' > "/home/${USERNAME}/.config/environment.d/cuda.conf"
CUDA_HOME=/usr/local/cuda
PATH=/usr/local/cuda/bin:${PATH}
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

exec '${KRDP_BIN}' \\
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
  GPU devices    : ${#RESOLVED_GPU_DEVICES[@]} attached (NVIDIA runtime: ${NVIDIA_ENABLED})
  Docker         : ${INSTALL_DOCKER} (isolated daemon inside container)
  CUDA toolkit   : ${INSTALL_CUDA}
  KRdp binary    : ${KRDP_BIN}
  Incus #4543 WA : ${WORKAROUND_INCUS_4543}
  KRdp scale WA  : ${WORKAROUND_KRDP_FRACTIONAL_SCALING}

Connect examples:
  # FreeRDP (with dynamic window resizing):
  xfreerdp /v:127.0.0.1:${RDP_PORT} /u:${USERNAME} /dynamic-resolution /cert:tofu

  # If your local FreeRDP build lacks an OpenH264 decoder, add /gfx:progressive:
  xfreerdp /v:127.0.0.1:${RDP_PORT} /u:${USERNAME} /dynamic-resolution /gfx:progressive /cert:tofu

  # Remmina / KRDC / Windows Remote Desktop:
  Connect to <host-ip>:${RDP_PORT} with username '${USERNAME}' and enable
  dynamic resolution in your client for automatic window resizing.

Quick checks inside the container:
  incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'vulkaninfo --summary'
  incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'docker run --rm hello-world'
  incus exec ${CONTAINER_NAME} -- su - ${USERNAME} -c 'nvcc --version'
====================================================================
EOF
