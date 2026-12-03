# Developer Notes

Internal architecture, verification commands, service management, and maintenance notes for [setup-fedora-kde-rdp.sh](../setup-fedora-kde-rdp.sh).

## Architecture Overview

- **Headless KDE Plasma 6 Wayland:**
  - `kwin_wayland_wrapper` is overridden via `~/.config/systemd/user/plasma-kwin_wayland.service.d/headless.conf` to run `--xwayland --virtual --width <W> --height <H> --scale <S> --no-lockscreen`.
  - `plasma-headless-session.service` runs `/usr/bin/startplasma-wayland` under a lingering systemd user manager (`loginctl enable-linger <username>`), so the desktop boots automatically when the container starts.
  - Screen locking (`kscreenlockerrc`), idle dimming/suspend (`powerdevilrc`), and KWallet prompts (`kwalletrc`) are disabled for unattended sessions.
  - A one-time Plasma startup update script at `/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js` disables floating panels and floating applets (`Floating: Disabled`) on first login without overriding future user changes.
  - Dolphin is preconfigured to show hidden files by default across all folders via `~/.config/dolphinrc` (`GlobalViewProps=true`) and `~/.local/share/dolphin/view_properties/global/.directory` (`HiddenFilesShown=true`).
- **Native RDP via KRdp (`krdpserver`):**
  - `krdp-headless.service` (bound to `plasma-workspace.target`) launches `~/.local/bin/start-krdp.sh`, which reads the RDP password from `/home/<username>/.config/krdp/password.txt` (mode `0600`) and runs `krdpserver --desktopfile org.kde.krdpserver --plasma --mode SharedAccess` on `0.0.0.0:3389` with a persistent self-signed TLS certificate (`~/.config/krdp/tls.{crt,key}`).
  - Using `--desktopfile org.kde.krdpserver --plasma` grants KWin's `org_kde_kwin_fake_input` and `zkde_screencast_unstable_v1` interfaces directly (no portal confirmation dialogs) and enables RDPEDISP (`DisplayControl`) dynamic window resizing.
  - Host port exposure uses an Incus `proxy` device (`listen=tcp:<addr>:<port> connect=tcp:127.0.0.1:3389`).
- **GPU, Vulkan & CUDA:**
  - KWin 6's `--virtual` OpenGL/EGL compositor and hardware Vulkan require a DRM render node (`/dev/dri/renderD*`) and `libglvnd-gles`, `mesa-dri-drivers`, `mesa-vulkan-drivers`, and `vulkan-loader`.
  - When an NVIDIA GPU is selected (via `--gpu all` on an NVIDIA host, `--gpu nvidia`, `--gpu nvidia:<index|pci|uuid>`, or a PCI/DRM ID with vendor `0x10de`), Incus `nvidia.runtime=true` and `nvidia.driver.capabilities=all` are enabled before first boot.
  - CUDA installation probes NVIDIA's Fedora CUDA repositories stepping down from `$FEDORA_VERSION` to `40` and picks the newest release publishing `cuda-toolkit` (e.g., `cuda-fedora44` on Fedora 45 until `cuda-fedora45` publishes `cuda-toolkit`). Only `cuda-toolkit` is installed — never the `cuda` / `nvidia-driver` metapackages — so host driver libraries injected by `nvidia.runtime=true` are never shadowed.
  - Environment wiring is placed in `/etc/profile.d/cuda.sh`, `/etc/ld.so.conf.d/cuda.conf`, and `~/.config/environment.d/cuda.conf`.
- **Isolated Docker:**
  - Configured before first boot with `security.nesting=true`, `security.syscalls.intercept.mknod=true`, and `security.syscalls.intercept.setxattr=true`.
  - Installs Fedora's `moby-engine`, `docker-cli`, `docker-compose`, `docker-buildx`, `containerd`, `fuse-overlayfs`, and `iptables-nft`, running an independent `dockerd` inside the container.
  - When CUDA is enabled, installs `nvidia-container-toolkit`, runs `nvidia-ctk runtime configure --runtime=docker`, and sets `no-cgroups = true` in `/etc/nvidia-container-runtime/config.toml` for unprivileged nesting.

## Verification Inside the Container

```bash
# Check hardware Vulkan passthrough
incus exec <container> -- su - <username> -c 'vulkaninfo --summary'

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
incus exec <container> -- systemctl --user -M <username>@ restart krdp-headless.service
```

Inspect Plasma and KRdp logs inside the container:

```bash
incus exec <container> -- journalctl --user -M <username>@ -u plasma-headless-session.service -u krdp-headless.service -f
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

## Removing the KRdp Fractional Scaling Workaround Later

To work around the pointer-offset bug under fractional scaling ([gist](https://gist.github.com/oldregime/ea93872c269566ac6efda246db851b55)), `setup-fedora-kde-rdp.sh` clones the matching `krdp` tag from `https://invent.kde.org/plasma/krdp.git`, patches `src/PlasmaScreencastV1Session.cpp` to populate `d->mappingId` (including `qApp->primaryScreen()->name()` for `createWorkspaceStream()`), builds and installs into `/usr/local` (`/usr/local/bin/krdpserver`, `/usr/local/lib64/libKRdp.so.6`, `/usr/local/share/applications/org.kde.krdpserver.desktop`), registers `/usr/local/lib64` via `/etc/ld.so.conf.d/krdp-local.conf`, and launches `/usr/local/bin/krdpserver` from `start-krdp.sh`.

All code for this workaround is fenced between `# >>> BEGIN WORKAROUND: krdp-fractional-scaling` and `# <<< END WORKAROUND: krdp-fractional-scaling` markers (default variable, `apply_krdp_fractional_scaling_workaround()`, CLI flag cases, and call site).

Once Fedora ships a `krdp` package containing the upstream fix:

1. Delete those four marked sections (plus the help/summary lines) from `setup-fedora-kde-rdp.sh`.
2. On existing containers, switch `~/.local/bin/start-krdp.sh` back to `/usr/bin/krdpserver`, remove `/usr/local/bin/krdpserver`, `/usr/local/lib64/libKRdp*`, `/usr/local/share/applications/org.kde.krdpserver.desktop`, and `/etc/ld.so.conf.d/krdp-local.conf`, run `ldconfig`, and restart `krdp-headless.service`.
