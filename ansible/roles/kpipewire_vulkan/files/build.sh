#!/usr/bin/env bash
set -euo pipefail
BUILD_ROOT="$(mktemp -d)"
trap 'rm -rf "$BUILD_ROOT"' EXIT
KPIPEWIRE_VULKAN_FFMPEG_PREFIX=/usr/local/ffmpeg-git
KPIPEWIRE_SRC_DIR="$1"
mkdir -p "${BUILD_ROOT}/ffmpeg-build"
(
  cd "${BUILD_ROOT}/ffmpeg-build"
  "/var/cache/incus-kde/ffmpeg/configure" \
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

cat <<'EOF' >/etc/ld.so.conf.d/00-kpipewire-vulkan.conf
/usr/local/lib64
EOF

# Persist /usr/local/lib64 precedence across every container boot: on NVIDIA containers
# (nvidia.runtime=true), Incus's nvidia-container-cli hook runs `ldconfig` with /usr/lib64
# as a positional arg before PID 1 starts (putting /usr/lib64 ahead of ld.so.conf.d), and
# systemd's built-in ldconfig.service is skipped. Running plain `ldconfig -X` at early boot
# restores /usr/local/lib64 precedence while preserving all host-mounted NVIDIA libraries.
cat <<'EOF' >/etc/systemd/system/kpipewire-vulkan-ldconfig.service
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
