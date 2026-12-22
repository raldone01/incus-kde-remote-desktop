#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 6. GPU, Vulkan, VA-API & NVIDIA/CUDA (Host-Hardware Gated)
# ---------------------------------------------------------------------------
section "GPU, Vulkan, VA-API & NVIDIA/CUDA (Host-Hardware Gated)"

# >>> BEGIN WORKAROUND: kpipewire-vulkan
host_has_vulkan_video_encode() {
  command -v vulkaninfo >/dev/null 2>&1 || return 1
  grep -q 'VK_KHR_video_encode_h264' <<<"$(vulkaninfo 2>/dev/null || true)"
}

assert_kpipewire_vulkan_krdp_maps() {
  local suffix="${1:-}"
  local krdp_pid krdp_maps
  krdp_pid="$(ct_exec pgrep -x krdpserver 2>/dev/null | head -n 1 || true)"
  if [[ -n "$krdp_pid" ]]; then
    krdp_maps="$(ct_exec cat "/proc/${krdp_pid}/maps" 2>/dev/null || true)"
    assert_contains "running krdpserver maps /usr/local/lib64/libKPipeWireRecord.so.6${suffix}" \
      "$krdp_maps" "/usr/local/lib64/libKPipeWireRecord.so.6"
    assert_not_contains "running krdpserver does not map stock /usr/lib64/libKPipeWireRecord.so.6${suffix}" \
      "$krdp_maps" "/usr/lib64/libKPipeWireRecord.so.6"
    assert_contains "running krdpserver maps local FFmpeg-git libavcodec${suffix}" \
      "$krdp_maps" "/usr/local/ffmpeg-git/lib64/libavcodec.so"
  elif [[ "$SKIP_KRDP" != true ]]; then
    fail "running krdpserver maps /usr/local/lib64/libKPipeWireRecord.so.6${suffix}" "krdpserver process not found"
  fi
}

assert_kpipewire_vulkan_post_reboot() {
  local suffix="${1:-}"
  local kpw_lib_path svc_active svc_result
  svc_active="$(ct_exec systemctl is-active kpipewire-vulkan-ldconfig.service 2>/dev/null || true)"
  assert_eq "kpipewire-vulkan-ldconfig.service is active${suffix}" "active" "$svc_active"
  svc_result="$(ct_exec systemctl show -p Result --value kpipewire-vulkan-ldconfig.service 2>/dev/null | tr -d '\r' || true)"
  assert_eq "kpipewire-vulkan-ldconfig.service exited with success${suffix}" "success" "$svc_result"
  kpw_lib_path="$(ct_exec bash -c "ldconfig -p | awk '/libKPipeWireRecord\\.so\\.6 /{print \$NF; exit}'" 2>/dev/null || true)"
  assert_eq "ldconfig -p resolves libKPipeWireRecord.so.6 to /usr/local/lib64/libKPipeWireRecord.so.6${suffix}" \
    "/usr/local/lib64/libKPipeWireRecord.so.6" \
    "$kpw_lib_path"
  assert_kpipewire_vulkan_krdp_maps "$suffix"
}

run_krdp_vulkan_video_probe() {
  local suffix="${1:-}"
  local vk_rdp_bin vk_rdp_host vk_rdp_port vk_log_since vk_env_args vk_force_arg krdp_vk_log vk_fail_before
  if ! host_has_vulkan_video_encode; then
    skip "KRdp Vulkan Video encoding check${suffix}" "host GPU does not advertise VK_KHR_video_encode_h264"
    return 0
  elif [[ "$CREATED_EPHEMERAL" != true && -z "$TARGET_PASSWORD" ]]; then
    skip "KRdp Vulkan Video encoding check${suffix}" "pass --password <pass> when testing an existing container"
    return 0
  elif ! command -v gcc >/dev/null 2>&1 || ! command -v pkg-config >/dev/null 2>&1 || ! pkg-config --exists freerdp3 freerdp-client3 winpr3 2>/dev/null; then
    skip "KRdp Vulkan Video encoding check${suffix}" "requires gcc, pkg-config, and freerdp-devel on host"
    return 0
  fi

  vk_rdp_bin="${TMP_TEST_DIR}/rdp-visual-test"
  # shellcheck disable=SC2046
  if [[ -x "$vk_rdp_bin" ]] || gcc -O2 -Wall -Wextra -o "$vk_rdp_bin" "${SCRIPT_DIR}/helpers/rdp-visual-test.c" $(pkg-config --cflags --libs freerdp3 freerdp-client3 winpr3) 2>&1; then
    vk_rdp_host=""
    vk_rdp_port=3389
    if [[ -n "$TEST_RDP_PROXY_PORT" ]]; then
      vk_rdp_host="127.0.0.1"
      vk_rdp_port="$TEST_RDP_PROXY_PORT"
    else
      vk_rdp_host="$(get_container_ip)"
    fi

    if [[ -z "$vk_rdp_host" ]]; then
      skip "KRdp Vulkan Video encoding check${suffix}" "could not determine container IPv4 address"
      return 0
    fi

    if [[ "$SKIP_GPU" == true ]]; then
      ATTACHED_ALL_GPUS=true
      VAAPI_SPEC="auto"
      resolve_vaapi_support
    fi

    vk_log_since="$(ct_exec date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
    # On AMD/Intel hosts that also expose a VA-API encoder, force h264_vulkan;
    # on NVIDIA-only hosts (decode-only VA-API), let kpipewire auto-select h264_vulkan.
    vk_env_args='QT_LOGGING_RULES=kpipewire_vulkan_logging.debug=true;kpipewire_record_logging.debug=true;org.kde.krdp*=true'
    if [[ "${VAAPI_AMD:-false}" == true || "${VAAPI_INTEL:-false}" == true ]]; then
      vk_force_arg='KPIPEWIRE_FORCE_ENCODER=h264_vulkan'
    else
      vk_force_arg=''
    fi

    ct_user_exec "
      export XDG_RUNTIME_DIR=/run/user/\$(id -u)
      export DBUS_SESSION_BUS_ADDRESS=unix:path=\${XDG_RUNTIME_DIR}/bus
      systemctl --user set-environment '${vk_env_args}' ${vk_force_arg}
      systemctl --user restart app-org.kde.krdpserver.service
    " >/dev/null 2>&1 || true

    for _ in $(seq 1 15); do
      ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1 && break
      sleep 1
    done

    assert_succeeds "KRdp accepts H.264 GFX probe session${suffix}" \
      "$vk_rdp_bin" \
      --host "$vk_rdp_host" \
      --port "$vk_rdp_port" \
      --user "$TARGET_USER" \
      --password "$TEST_PASSWORD" \
      --probe-h264 \
      --timeout 20

    krdp_vk_log="$(ct_user_exec "XDG_RUNTIME_DIR=/run/user/\$(id -u) journalctl --user -u app-org.kde.krdpserver.service --since '${vk_log_since}' --no-pager" 2>/dev/null || true)"
    vk_fail_before="$FAIL_COUNT"
    assert_contains "KRdp detects Vulkan Video encoding on GPU${suffix}" "$krdp_vk_log" "Vulkan: video encoding available on"
    assert_contains "KRdp selects h264_vulkan video encoder${suffix}" "$krdp_vk_log" "Using video encoder h264_vulkan"
    assert_not_contains "KRdp FFmpeg version meets >= 9.2 requirement${suffix}" "$krdp_vk_log" "FFmpeg >= 9.2 is required for Vulkan Video encoding"
    assert_not_contains "KRdp required Vulkan filters (hwmap, scale_vulkan) are available${suffix}" "$krdp_vk_log" "required Vulkan filters (hwmap, scale_vulkan) are unavailable"
    assert_not_contains "KRdp configures Vulkan filter graph without error${suffix}" "$krdp_vk_log" "Failed to configure Vulkan filter graph"
    assert_not_contains "KRdp creates Vulkan hardware device context without error${suffix}" "$krdp_vk_log" "Failed to create Vulkan hardware device context"
    assert_not_contains "KRdp does not fall back to software libopenh264${suffix}" "$krdp_vk_log" "libopenh264"
    assert_not_contains "KRdp does not fall back to software libx264${suffix}" "$krdp_vk_log" "libx264"
    assert_not_contains "KRdp encoder creation succeeds${suffix}" "$krdp_vk_log" "No encoder could be created"
    if ((FAIL_COUNT > vk_fail_before)) && [[ -n "$krdp_vk_log" ]]; then
      printf '  [diag] KRdp Vulkan Video journal%s:\n%s\n' "$suffix" "$krdp_vk_log"
    fi

    # Restore default krdpserver environment
    ct_user_exec "
      export XDG_RUNTIME_DIR=/run/user/\$(id -u)
      export DBUS_SESSION_BUS_ADDRESS=unix:path=\${XDG_RUNTIME_DIR}/bus
      systemctl --user unset-environment QT_LOGGING_RULES KPIPEWIRE_FORCE_ENCODER
      systemctl --user restart app-org.kde.krdpserver.service
    " >/dev/null 2>&1 || true
    for _ in $(seq 1 15); do
      ct_exec bash -c "ss -tln | grep -q ':3389 '" >/dev/null 2>&1 && break
      sleep 1
    done
  else
    fail "build headless FreeRDP 3 client for Vulkan Video probe${suffix}" "gcc compilation failed"
  fi
}
# <<< END WORKAROUND: kpipewire-vulkan

if [[ "$SKIP_GPU" == true ]]; then
  skip "GPU, Vulkan, VA-API & NVIDIA/CUDA checks" "skipped by flag (--skip-gpu)"
else
  if [[ -d /dev/dri ]] && compgen -G "/dev/dri/renderD*" >/dev/null; then
    if command -v vulkaninfo >/dev/null 2>&1 && grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU' <<<"$(vulkaninfo --summary 2>/dev/null || true)"; then
      VULKAN_OUT="$(ct_user_exec 'vulkaninfo --summary' 2>/dev/null || true)"
      if grep -qiE 'PHYSICAL_DEVICE_TYPE_(DISCRETE|INTEGRATED|VIRTUAL)_GPU' <<<"$VULKAN_OUT"; then
        pass "hardware Vulkan GPU visible inside container"
      else
        fail "hardware Vulkan GPU visible inside container" "no non-CPU Vulkan device reported by vulkaninfo"
      fi
    else
      skip "Vulkan GPU passthrough check" "no hardware Vulkan GPU detected via vulkaninfo on host"
    fi
  else
    skip "Vulkan GPU passthrough check" "no DRM render nodes (/dev/dri/renderD*) on host"
  fi

  export ATTACHED_ALL_GPUS=true
  export VAAPI_SPEC="auto"
  resolve_vaapi_support
  if [[ "$VAAPI_ENABLED" == true ]] && ct_exec test -x /usr/bin/vainfo >/dev/null 2>&1; then
    VAAPI_LABEL="$VAAPI_SUMMARY"
    assert_succeeds "vainfo succeeds inside container (${VAAPI_LABEL})" \
      ct_user_exec 'vainfo --display drm --device /dev/dri/renderD128'
  elif [[ "$VAAPI_ENABLED" == true ]]; then
    skip "VA-API check" "libva-utils/vainfo not installed in container (--no-vaapi)"
  else
    skip "VA-API check" "no VA-API capable GPU detected on host"
  fi

  if host_has_nvidia_gpu; then
    if ! command -v nvidia-container-cli >/dev/null 2>&1; then
      skip "NVIDIA GPU & CUDA checks" "nvidia-container-cli not installed on host"
    else
      assert_succeeds "nvidia-smi works inside container" ct_user_exec 'nvidia-smi'
      assert_succeeds "nvidia-drm_gbm.so symlink exists" ct_exec test -L /usr/lib64/gbm/nvidia-drm_gbm.so

      CUDA_BIN_BUILT=false
      if requested cuda ct_exec test -x /usr/local/cuda/bin/nvcc; then
        assert_succeeds "CUDA nvcc --version works" ct_user_exec 'nvcc --version >/dev/null'
        assert_succeeds "nvtop is installed in container" ct_user_exec 'command -v nvtop >/dev/null'
        if [[ -f "${SCRIPT_DIR}/helpers/cuda-vector-add.cu" ]]; then
          incus file push "${SCRIPT_DIR}/helpers/cuda-vector-add.cu" "${TARGET_CONTAINER}/tmp/cuda-vector-add.cu" --mode=0644
          NVCC_OUT=""
          if NVCC_OUT="$(ct_user_exec 'nvcc -O2 -allow-unsupported-compiler --cudart static -o /tmp/cuda-vector-add /tmp/cuda-vector-add.cu' 2>&1)"; then
            pass "compile CUDA vector-add program with nvcc"
            CUDA_BIN_BUILT=true
            assert_succeeds "run compiled CUDA vector-add kernel on GPU" \
              ct_user_exec '/tmp/cuda-vector-add'
          else
            fail "compile CUDA vector-add program with nvcc" "command failed: ${NVCC_OUT}"
          fi
        else
          fail "CUDA vector-add helper exists" "missing tests/helpers/cuda-vector-add.cu"
        fi
      else
        skip "CUDA toolkit, nvtop & GPU compute checks" "NVIDIA support tools not installed in container (--no-cuda)"
      fi

      if [[ "$SKIP_DOCKER" == true ]]; then
        skip "Docker NVIDIA GPU passthrough checks" "skipped by flag (--skip-docker)"
      elif ct_exec rpm -q moby-engine >/dev/null 2>&1 && ct_exec rpm -q nvidia-container-toolkit >/dev/null 2>&1; then
        assert_succeeds "nvidia-container-toolkit is installed in container" \
          ct_exec rpm -q nvidia-container-toolkit
        assert_succeeds "Docker daemon configured with nvidia runtime" \
          ct_exec grep -q '"nvidia"' /etc/docker/daemon.json
        assert_succeeds "nvidia-container-runtime sets no-cgroups = true" \
          ct_exec grep -qE '^no-cgroups[[:space:]]*=[[:space:]]*true' /etc/nvidia-container-runtime/config.toml

        if [[ "$WITH_DOCKER_RUN" == true ]]; then
          # shellcheck disable=SC2016
          CT_FEDORA_VER="$(ct_exec bash -c '. /etc/os-release && printf "%s" "$VERSION_ID"' 2>/dev/null || printf '%s' "$FEDORA_VERSION")"
          CUDA_DOCKER_IMAGE="registry.fedoraproject.org/fedora:${CT_FEDORA_VER}"
          assert_succeeds "Docker --gpus all exposes NVIDIA GPU (nvidia-smi)" \
            ct_user_exec "docker run --rm --gpus all -e NVIDIA_DRIVER_CAPABILITIES=compute,utility '${CUDA_DOCKER_IMAGE}' nvidia-smi >/dev/null"
          if [[ "$CUDA_BIN_BUILT" == true ]]; then
            assert_succeeds "Docker --gpus all runs compiled CUDA vector-add kernel on GPU" \
              ct_user_exec "docker run --rm --gpus all -e NVIDIA_DRIVER_CAPABILITIES=compute,utility -v /tmp/cuda-vector-add:/cuda-vector-add:ro '${CUDA_DOCKER_IMAGE}' /cuda-vector-add"
          else
            skip "Docker --gpus all CUDA kernel test" "CUDA vector-add binary was not built (--no-cuda or nvcc failed)"
          fi
        else
          skip "Docker --gpus all GPU & CUDA runtime tests" "slow network test (pass --with-docker-run or --all to enable)"
        fi
      else
        skip "Docker NVIDIA GPU passthrough checks" "Docker not installed in container (--no-docker)"
      fi

      ct_exec rm -f /tmp/cuda-vector-add /tmp/cuda-vector-add.cu >/dev/null 2>&1 || true
    fi
  else
    skip "NVIDIA GPU & CUDA checks" "no NVIDIA GPU detected on host"
  fi

  # >>> BEGIN WORKAROUND: kpipewire-vulkan
  KPW_OVERRIDE_INSTALLED=false
  if requested kpipewire_vulkan ct_exec test -e /usr/local/lib64/libKPipeWireRecord.so.6; then
    KPW_OVERRIDE_INSTALLED=true
  fi
  KPW_LIB_PATH="$(ct_exec bash -c "ldconfig -p | awk '/libKPipeWireRecord\\.so\\.6 /{print \$NF; exit}'" 2>/dev/null || true)"
  if [[ "$KPW_OVERRIDE_INSTALLED" == true ]]; then
    assert_eq "ldconfig -p resolves libKPipeWireRecord.so.6 to /usr/local/lib64/libKPipeWireRecord.so.6" \
      "/usr/local/lib64/libKPipeWireRecord.so.6" \
      "$KPW_LIB_PATH"
    assert_succeeds "kpipewire-vulkan-ldconfig.service is enabled" \
      ct_exec systemctl is-enabled kpipewire-vulkan-ldconfig.service
    assert_succeeds "kpipewire Vulkan Video override contains h264_vulkan" \
      ct_exec grep -qa 'h264_vulkan' /usr/local/lib64/libKPipeWireRecord.so.6
    KPW_LDD="$(ct_exec ldd /usr/local/lib64/libKPipeWireRecord.so.6 2>/dev/null || true)"
    assert_contains "libKPipeWireRecord links against local FFmpeg-git libavcodec" "$KPW_LDD" "/usr/local/ffmpeg-git/lib64/libavcodec.so"
    assert_contains "libKPipeWireRecord links against local FFmpeg-git libavfilter" "$KPW_LDD" "/usr/local/ffmpeg-git/lib64/libavfilter.so"
    FFMPEG_GIT_FILTERS="$(ct_exec /usr/local/ffmpeg-git/bin/ffmpeg -hide_banner -filters 2>/dev/null || true)"
    assert_contains "local FFmpeg-git includes scale_vulkan filter" "$FFMPEG_GIT_FILTERS" "scale_vulkan"
    assert_contains "local FFmpeg-git includes hwmap filter" "$FFMPEG_GIT_FILTERS" "hwmap"
    assert_kpipewire_vulkan_krdp_maps ""
    if [[ "$KPW_LIB_PATH" == "/usr/local/lib64/libKPipeWireRecord.so.6" ]]; then
      run_krdp_vulkan_video_probe ""
    fi
  elif [[ -n "$KPW_LIB_PATH" ]] && ct_exec bash -c "grep -qa 'h264_vulkan' '${KPW_LIB_PATH}'" 2>/dev/null; then
    pass "kpipewire Vulkan Video override active (${KPW_LIB_PATH})"
    run_krdp_vulkan_video_probe ""
  elif host_has_vulkan_video_encode; then
    skip "KRdp Vulkan Video encoding check" "container uses stock kpipewire (pass -- --workaround-kpipewire-vulkan)"
  else
    skip "KRdp Vulkan Video encoding check" "host GPU does not advertise VK_KHR_video_encode_h264"
  fi
  # <<< END WORKAROUND: kpipewire-vulkan
fi
