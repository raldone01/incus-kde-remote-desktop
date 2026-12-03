# Developer Notes

Internal architecture, verification commands, service management, and maintenance notes for [setup-fedora-kde-rdp.sh](../setup-fedora-kde-rdp.sh).

## Architecture Overview

- **Headless KDE Plasma 6 Wayland:**
  - `kwin_wayland_wrapper` is overridden via `~/.config/systemd/user/plasma-kwin_wayland.service.d/headless.conf` to run `--xwayland --virtual --width <W> --height <H> --scale <S> --no-lockscreen`.
  - `plasma-headless-session.service` runs `/usr/bin/startplasma-wayland` under a lingering systemd user manager (`loginctl enable-linger <username>`), so the desktop boots automatically when the container starts.
  - Screen locking (`kscreenlockerrc`), idle dimming/suspend (`powerdevilrc`), and KWallet prompts (`kwalletrc`) are disabled for unattended sessions.
  - A one-time Plasma startup update script at `/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js` disables floating panels and floating applets (`Floating: Disabled`) on first login without overriding future user changes.
  - Dolphin is preconfigured to show hidden files by default across all folders via `~/.config/dolphinrc` (`GlobalViewProps=true`) and `~/.local/share/dolphin/view_properties/global/.directory` (`HiddenFilesShown=true`).
- **Native RDP via KRdp (`krdpserver`) in Portal Mode:**
  - KRdp runs in standard XDG Desktop Portal mode (without `--plasma`) via Fedora's packaged `app-org.kde.krdpserver.service`, customized with a user drop-in at `~/.config/systemd/user/app-org.kde.krdpserver.service.d/headless.conf`.
  - Running under the `app-org.kde.krdpserver.service` unit name allows `xdg-desktop-portal` to derive `app_id = "org.kde.krdpserver"` from the process cgroup.
  - An `ExecStartPre` hook pre-authorizes `org.kde.krdpserver` in `org.freedesktop.impl.portal.PermissionStore` (`kde-authorized` / `remote-desktop` -> `yes`), bypassing the interactive portal consent dialog headlessly.
  - `ExecStart` runs `~/.local/bin/start-krdp.sh`, which reads the RDP password from `/home/<username>/.config/krdp/password.txt` (mode `0600`) and execs `/usr/bin/krdpserver --mode SharedAccess` on `0.0.0.0:3389` with a persistent self-signed TLS certificate (`~/.config/krdp/tls.{crt,key}`).
  - In portal mode with a single headless virtual output, `xdg-desktop-portal-kde` streams the output directly and provides `mapping_id` to `PortalSession` (so fractional scaling pointer mapping works with stock Fedora `krdp`), while `VideoStream` handles dynamic RDP window resizing (RDPEDISP / `DisplayControl`).
  - Host port exposure uses an Incus `proxy` device (`listen=tcp:<addr>:<port> connect=tcp:127.0.0.1:3389`).
- **Passwords:**
  - The Linux user password (`USER_PASSWORD`) and RDP password (`RDP_PASSWORD`) are prompted separately. The Linux password is applied via `chpasswd` from a temporary file that is immediately deleted; only the RDP password is persisted in `/home/<username>/.config/krdp/password.txt` (mode `0600`).
- **GPU, Vulkan, EGL & CUDA:**
  - KWin 6's `--virtual` OpenGL/EGL compositor and hardware Vulkan require a DRM render node (`/dev/dri/renderD*`) and `libglvnd-gles`, `mesa-dri-drivers`, `mesa-vulkan-drivers`, and `vulkan-loader`.
  - When an NVIDIA GPU is selected (via `--gpu all` on an NVIDIA host, `--gpu nvidia`, `--gpu nvidia:<index|pci|uuid>`, or a PCI/DRM ID with vendor `0x10de`):
    - Incus `nvidia.runtime=true` and `nvidia.driver.capabilities=all` are enabled before first boot.
    - Host NVIDIA JSON manifests (`/usr/share/vulkan/icd.d/nvidia_icd.json`, `/usr/share/vulkan/implicit_layer.d/nvidia_layers.json`, and `/usr/share/glvnd/egl_vendor.d/10_nvidia.json`) are bind-mounted read-only from the host.
    - Inside the container, `egl-gbm`, `egl-wayland`, and `egl-wayland2` are installed, and `/usr/lib64/gbm/nvidia-drm_gbm.so` is symlinked to the unversioned `libnvidia-allocator.so.1` SONAME so KWin uses NVIDIA EGL/GBM compositing (preventing DMA-BUF tiling/stride mismatches with Vulkan) and survives host NVIDIA driver updates.
  - **VA-API hardware video acceleration (for KRdp `h264_vaapi` and media apps):**
    - `resolve_vaapi_support()` inspects attached host GPU render nodes (plus any explicit `--vaapi /dev/dri/renderD<N>` node attached via `unix-char`) and only installs VA-API drivers when a hardware accelerator is available.
    - **AMD (`0x1002`):** Enables RPM Fusion Free and installs `mesa-va-drivers-freeworld` (`/usr/lib64/dri-freeworld/radeonsi_drv_video.so`, which restores patent-encumbered H.264/HEVC VA-API encoding stripped from stock Fedora Mesa).
    - **Intel (`0x8086`):** Installs Fedora's `libva-intel-media-driver` and RPM Fusion Nonfree's `intel-media-driver` (`/usr/lib64/dri-nonfree/iHD_drv_video.so`) for full QuickSync H.264/HEVC/AV1 VA-API encoding.
    - **NVIDIA (`0x10de`):** Installs Fedora's `libva-nvidia-driver` (NVDEC VA-API decode; note NVIDIA VA-API is decode-only — KRdp `h264_vaapi` hardware encoding requires an Intel or AMD session render node). Sets `LIBVA_DRIVER_NAME=nvidia` in `~/.config/environment.d/vaapi.conf` only when no Intel/AMD VA-API accelerator is attached.
    - **Other DRM nodes:** Probed with host `vainfo` (if installed) for `VAEntrypointEncSlice` / `VAEntrypointEncSliceLP` / `VAEntrypointVLD` before enabling.
  - CUDA installation probes NVIDIA's Fedora CUDA repositories stepping down from `$FEDORA_VERSION` to `40` and picks the newest release publishing `cuda-toolkit`. Only `cuda-toolkit` is installed — never the `cuda` / `nvidia-driver` metapackages — so host driver libraries injected by `nvidia.runtime=true` are never shadowed.
  - Environment wiring is placed in `/etc/profile.d/cuda.sh`, `/etc/ld.so.conf.d/cuda.conf`, and `~/.config/environment.d/cuda.conf`.
- **Isolated Docker:**
  - Configured before first boot with `security.nesting=true`, `security.syscalls.intercept.mknod=true`, and `security.syscalls.intercept.setxattr=true`.
  - Installs Fedora's `moby-engine`, `docker-cli`, `docker-compose`, `docker-buildx`, `containerd`, `fuse-overlayfs`, and `iptables-nft`, running an independent `dockerd` inside the container.
  - When CUDA is enabled, installs `nvidia-container-toolkit`, runs `nvidia-ctk runtime configure --runtime=docker`, and sets `no-cgroups = true` in `/etc/nvidia-container-runtime/config.toml` for unprivileged nesting.

## Verification Inside the Container

```bash
# Check hardware Vulkan passthrough
incus exec <container> -- su - <username> -c 'vulkaninfo --summary'

# Check VA-API profiles (look for VAProfileH264* with VAEntrypointEncSlice for KRdp h264_vaapi)
incus exec <container> -- su - <username> -c 'vainfo --display drm --device /dev/dri/renderD128'

# Check KWin active compositing renderer (from inside the user session)
incus exec <container> -- su - <username> -c \
  'XDG_RUNTIME_DIR=/run/user/$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus busctl --user call org.kde.KWin /KWin org.kde.KWin supportInformation | sed "s/\\\\n/\n/g" | grep -iE "Compositing|OpenGL|Driver|GPU|EGL"'

# Check portal pre-authorization for KRdp
incus exec <container> -- su - <username> -c \
  'XDG_RUNTIME_DIR=/run/user/$(id -u) DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/$(id -u)/bus busctl --user call org.freedesktop.impl.portal.PermissionStore /org/freedesktop/impl/portal/PermissionStore org.freedesktop.impl.portal.PermissionStore Lookup ss kde-authorized remote-desktop'

# Check isolated Docker engine
incus exec <container> -- su - <username> -c 'docker run --rm hello-world'

# Check CUDA compiler (and nvidia-smi / GPU Docker on NVIDIA hosts)
incus exec <container> -- su - <username> -c 'nvcc --version'
incus exec <container> -- su - <username> -c 'nvidia-smi'
incus exec <container> -- su - <username> -c 'docker run --rm --gpus all nvidia/cuda:12.6.0-base-ubuntu24.04 nvidia-smi'
```

## Managing the Password & Services

The RDP password is stored inside the container at `/home/<username>/.config/krdp/password.txt` (mode `0600`). To change it later, edit that file and restart the KRdp user service:

```bash
incus exec <container> -- systemctl --user -M <username>@ restart app-org.kde.krdpserver.service
```

Inspect Plasma, portal, and KRdp logs inside the container:

```bash
incus exec <container> -- su - <username> -c \
  'XDG_RUNTIME_DIR=/run/user/$(id -u) journalctl --user -u plasma-headless-session.service -u plasma-xdg-desktop-portal-kde.service -u app-org.kde.krdpserver.service -f'
```

## Removing the `lxc/incus#4543` Workaround Later

All code for `--workaround-incus-4543` ([lxc/incus#4543](https://github.com/lxc/incus/issues/4543)) in `setup-fedora-kde-rdp.sh` is fenced between `# >>> BEGIN WORKAROUND: lxc/incus#4543` and `# <<< END WORKAROUND: lxc/incus#4543` markers (default variable, CLI flag case, `apply_incus_issue_4543_workaround()`, and call site).

Once your host Incus includes the upstream fix:

1. Delete those four marked sections (and the `--workaround-incus-4543` help line) from `setup-fedora-kde-rdp.sh`.
2. Optionally remove the workaround `unix-char` devices from existing containers:
   ```bash
   for d in nvidiactl nvidia-uvm nvidia-uvm-tools nvidia-modeset nvidia-cap1 nvidia-cap2; do
     incus config device remove <container> "incus-4543-${d}" 2>/dev/null || true
   done
   ```

> **Note for host reboots with CUDA:** On some NVIDIA hosts, `/dev/nvidia-uvm` is not created until `nvidia_uvm` is initialized after boot. Running `nvidia-modprobe -u -c=0` via a host boot service (ordered `Before=incus-startup.service`) ensures `/dev/nvidia-uvm` exists before auto-started containers boot.
