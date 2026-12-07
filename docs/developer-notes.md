# Developer Notes

Internal architecture, verification commands, service management, and maintenance notes for [setup-fedora-kde-rdp.sh](../setup-fedora-kde-rdp.sh).

## Architecture Overview

- **Headless KDE Plasma 6 Wayland:**
  - `kwin_wayland_wrapper` is overridden via `~/.config/systemd/user/plasma-kwin_wayland.service.d/headless.conf` to run `--xwayland --virtual --width <W> --height <H> --no-lockscreen`, and `~/.config/kwinoutputconfig.json` is pre-seeded with the requested integer or fractional `scale` (`--scale` is intentionally not passed to `kwin_wayland --virtual` because KWin multiplies the virtual output's physical pixel size by `--scale` while leaving output scale at `1`).
  - `plasma-headless-session.service` runs `/usr/bin/startplasma-wayland` under a lingering systemd user manager (`loginctl enable-linger <username>`) with `Restart=always` and `StartLimitIntervalSec=0`, so the desktop boots automatically on container start and cleanly restarts if the user logs out of Plasma instead of leaving RDP dead.
  - `/etc/polkit-1/rules.d/50-container-power.rules` grants the container user `org.freedesktop.login1.{reboot,power-off,halt}*` and `set-wall-message` without an active `logind` seat challenge, so KDE's Restart/Shut Down actions and unprivileged `systemctl reboot` work cleanly from the headless session.
  - Screen locking (`kscreenlockerrc`) and idle dimming/suspend (`powerdevilrc`) are disabled for unattended sessions, while KWallet (`kf6-kwallet`, `kwalletmanager5`, `pam-kwallet`) remains installed and enabled alongside a full-featured Plasma 6 desktop package set (including weak dependencies, KIO plugins/thumbnails, portals, and core KDE apps).
  - A one-time Plasma startup update script at `/usr/share/plasma/shells/org.kde.plasma.desktop/contents/updates/99-disable-floating-panels.js` disables floating panels and floating applets (`Floating: Disabled`) on first login without overriding future user changes.
  - Dolphin is preconfigured to show hidden files by default across all folders via `~/.config/dolphinrc` (`GlobalViewProps=true`) and `~/.local/share/dolphin/view_properties/global/.directory` (`HiddenFilesShown=true`).
  - Installed IDEs (VS Code `com.microsoft.VSCode.desktop` / `code.desktop` and Google Antigravity `antigravity.desktop`) are pinned to the KDE Plasma Start Menu (Kickoff) Favorites on first login via `~/.config/kicker-extra-favoritesrc` (`Append=...`), while leaving later user customizations intact.
  - `/etc/firefox/policies/policies.json` sets `NoDefaultBookmarks: true` and resets Fedora's default start page/pinned tile to `about:home` / `[]` (`Status: "default"` so users can still customize them), and `--browsers` removes Fedora's `fedoraproject.org/start` homepage/first-run tab from `/etc/chromium/master_preferences`.
  - On Fedora 45+ (where OpenSSL 4 is the system default), `openssl3-libs` (`libssl.so.3` / `libcrypto.so.3`) is installed by default for compatibility with OpenSSL 3 binaries.
- **Native RDP via KRdp (`krdpserver`) in Portal Mode:**
  - KRdp runs in standard XDG Desktop Portal mode (without `--plasma`) via Fedora's packaged `app-org.kde.krdpserver.service`, customized with a user drop-in at `~/.config/systemd/user/app-org.kde.krdpserver.service.d/headless.conf` (explicitly ordering after `graphical-session.target` / `xdg-desktop-portal.service` / `plasma-xdg-desktop-portal-kde.service` with `Restart=always` and `StartLimitIntervalSec=0` so KRdp stops cleanly before portals tear down on logout and restarts reliably after portals are up).
  - Running under the `app-org.kde.krdpserver.service` unit name allows `xdg-desktop-portal` to derive `app_id = "org.kde.krdpserver"` from the process cgroup.
  - An `ExecStartPre` hook pre-authorizes `org.kde.krdpserver` in `org.freedesktop.impl.portal.PermissionStore` (`kde-authorized` / `remote-desktop` -> `yes`), bypassing the interactive portal consent dialog headlessly.
  - `~/.config/krdpserverrc` enables `SystemUserEnabled=true` (PAM host-user authentication), `ExclusiveMode=false` (`SharedAccess`), `ListenPort=3389`, and points to the persistent self-signed TLS certificate (`~/.config/krdp/tls.{crt,key}`). Fedora's packaged `ExecStart=/usr/bin/krdpserver` runs directly with no `--username`/`--password` flags on the command line and no KWallet dependency.
  - The drop-in sets `NoNewPrivileges=false` so `pam_unix.so` can invoke the setuid-root `/usr/sbin/unix_chkpwd` helper to validate the user's password against `/etc/shadow`. Because PAM requires the plaintext password over the TLS tunnel, KRdp disables NLA (`FreeRDP_TlsSecurity=true`, `FreeRDP_NlaSecurity=false`); clients such as Windows `mstsc` must supply/save credentials ahead of time.
  - In portal mode with a single headless virtual output, `xdg-desktop-portal-kde` streams the output directly and provides `mapping_id` to `PortalSession` (so fractional scaling pointer mapping works with stock Fedora `krdp`), while `VideoStream` handles dynamic RDP window resizing (RDPEDISP / `DisplayControl`).
  - Optional host port exposure uses an Incus `proxy` device (`rdp`, `listen=tcp:<addr>:<port> connect=tcp:127.0.0.1:3389`) only when `--proxy-rdp-host-port` is passed; otherwise KRdp listens on container port `3389`.
- **Hardened OpenSSH Server (`sshd`):**
  - `openssh-server` is always installed and `sshd.service` is enabled on boot (`systemctl enable --now sshd.service`), listening on default container port `22`.
  - `/etc/ssh/sshd_config.d/10-hardened.conf` (ordered before Fedora's `40-*`/`50-*` drop-ins so its first-match directives always win) sets `Port 22`, `PermitRootLogin no`, `PubkeyAuthentication yes`, `PasswordAuthentication no`, `KbdInteractiveAuthentication no`, and `AuthenticationMethods publickey`.
  - Public keys passed via repeatable `-k, --authorized-key` (or newline-separated `SSH_AUTHORIZED_KEYS`, accepting either literal key lines or `.pub`/`authorized_keys` file paths) are validated, deduplicated, and written to `/home/<username>/.ssh/authorized_keys` (`0600`, `~/.ssh` `0700`).
  - Optional host port exposure uses an Incus `proxy` device (`ssh`, `listen=tcp:<addr>:<port> connect=tcp:127.0.0.1:22`) only when `--proxy-ssh-host-port` is passed.
- **Passwords:**
  - A single user password (`USER_PASSWORD`) is prompted (or read from the environment), applied via `chpasswd` from a temporary file that is immediately deleted, and used for both Linux and RDP logins via PAM. No plaintext RDP password file is written to disk.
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
  - Gated by `INSTALL_CUDA` (`--cuda` / `--no-cuda`, default `auto`, which resolves to `true` when an NVIDIA GPU is passed through and `false` otherwise): installs `cuda-toolkit`, `nvtop`, and (when Docker is enabled) `nvidia-container-toolkit`.
- **Isolated Docker:**
  - Configured before first boot with `security.nesting=true`, `security.syscalls.intercept.mknod=true`, and `security.syscalls.intercept.setxattr=true`.
  - Installs Fedora's `moby-engine`, `docker-cli`, `docker-compose`, `docker-buildx`, `containerd`, `fuse-overlayfs`, and `iptables-nft`, running an independent `dockerd` inside the container.
  - When NVIDIA GPU passthrough (`NVIDIA_ENABLED=true`) or CUDA (`INSTALL_CUDA=true`) is enabled alongside Docker, installs `nvidia-container-toolkit`, runs `nvidia-ctk runtime configure --runtime=docker`, and sets `no-cgroups = true` in `/etc/nvidia-container-runtime/config.toml` for unprivileged nesting.
- **Dev & Build Tools (`INSTALL_DEV_TOOLS=true`, opt-out via `--no-dev-tools`):**
  - Installs `openssh-clients`, `git`, `fastfetch`, `htop`, `uv`, `conda`, `mamba` (`mamba`/`micromamba`), Fedora's Rust toolchain (`rust`, `cargo`, `clippy`, `rustfmt`, `rust-analyzer`, `rust-src`), and standard C/C++ build tools (`gcc`, `gcc-c++`, `clang`, `lld`, `make`, `cmake`, `ninja-build`, `meson`, `autoconf`, `automake`, `libtool`, `pkgconf-pkg-config`, `binutils`, `glibc-devel`, `bison`, `flex`, `gdb`, `strace`, `patch`, `diffutils`, `file`, `gettext`, `openssl-devel`).
  - Enables and starts the user `ssh-agent.socket` unit (`%t/ssh-agent.socket`), exporting `SSH_AUTH_SOCK` via `~/.config/environment.d/ssh-agent.conf` (for Plasma/graphical apps) and `/etc/profile.d/ssh-agent.sh` (for non-graphical login shells).
  - Adds `~/.cargo/bin` to `PATH` via `~/.config/environment.d/cargo.conf` and `/etc/profile.d/cargo.sh`.
- **Visual Studio Code (`INSTALL_VSCODE=true`, opt-out via `--no-vscode`):**
  - Imports Microsoft's RPM signing key, configures `/etc/yum.repos.d/vscode.repo`, and installs the `code` package.
- **Google Antigravity (`INSTALL_ANTIGRAVITY=false`, opt-in via `--antigravity`):**
  - Installs Electron/GTK runtime dependencies (`gtk3`, `nss`, `alsa-lib`, `libXScrnSaver`, `libXtst`, `at-spi2-atk`, `cups-libs`, `mesa-libgbm`, `libnotify`, `xdg-utils`, `libsecret`), downloads the latest official Linux tarball (`linux-x64` or `linux-arm`) discovered from `https://antigravity.google/docs/getting-started.md`, extracts it to `/opt/antigravity`, symlinks `/usr/local/bin/antigravity`, extracts `icon.png` from `/opt/antigravity/resources/app.asar` into `/usr/share/pixmaps/antigravity.png` and `/usr/share/icons/hicolor/<W>x<H>/apps/antigravity.png`, and installs `/usr/share/applications/antigravity.desktop` with `Icon=antigravity`.
  - After user creation, runs Google's official Antigravity CLI installer (`https://antigravity.google/cli/install.sh`) as `$USERNAME` so `agy` is installed into `~/.local/bin/agy` and can self-update cleanly.
- **Web Browsers (`INSTALL_BROWSERS=false`, opt-in via `--browsers`):**
  - Installs Fedora's `chromium` and `firefox` packages, and on `x86_64` imports Google's RPM signing key, configures `/etc/yum.repos.d/google-chrome.repo`, and installs `google-chrome-stable`.
- **Non-free FFmpeg & Codecs (`INSTALL_NONFREE_FFMPEG=false`, opt-in via `--nonfree-ffmpeg`):**
  - Enables RPM Fusion Free and Nonfree via `ensure_rpmfusion_free()` / `ensure_rpmfusion_nonfree()`, runs `dnf swap -y ffmpeg-free ffmpeg --allowerasing`, and installs `x264`, `x265`, `fdk-aac`, `lame`, `opus-tools`, `svt-av1`, `gstreamer1-plugins-bad-freeworld`, `gstreamer1-plugins-ugly`, `gstreamer1-plugin-libav`, `gstreamer1-plugin-openh264`, and `mozilla-openh264`.
- **Host Timezone Sync (`HOST_TIMEZONE=true`, opt-out via `--no-host-timezone`):**
  - `detect_host_timezone()` resolves the host IANA timezone name (e.g. `Europe/Vienna`) from `/etc/localtime` symlink (`*/zoneinfo/...`), falling back to `timedatectl show -p Timezone --value` and `/etc/timezone`.
  - After core packages (including `tzdata`) are installed and before user/desktop services start, `configure_container_timezone()` applies the timezone inside the container via `timedatectl set-timezone` (falling back to `ln -sfn "../usr/share/zoneinfo/<tz>" /etc/localtime`). Using a proper `/usr/share/zoneinfo/` symlink rather than bind-mounting host `/etc/localtime` keeps `timedatectl`, Qt/KDE Plasma's `QTimeZone::systemTimeZoneId()`, and System Settings -> Date & Time working cleanly and persistently across reboots.
- **Opt-in Local Fedora RPM Cache (`--rpm-cache` / `--rpm-cache-dir <dir>`):**
  - Bind-mounts `<cache-dir>/fedora-<FEDORA_VERSION>` (default `<repo>/.rpm-cache/fedora-<ver>`, gitignored) into `/var/cache/libdnf5` with Incus `shift=true` before first boot, and writes a temporary `/etc/dnf/libdnf5.conf.d/99-rpm-cache.conf` enabling `keepcache=True` so all provisioning `dnf install` calls (KDE, VA-API, VS Code, dev tools, Docker, CUDA, etc.) populate and reuse the host cache.
  - Once package installation finishes (or on script exit/failure via the `EXIT` trap), removes `99-rpm-cache.conf`, `chown`s cached files to the invoking host UID/GID so the cache can be removed without `sudo`, and hot-detaches the `rpm-cache` Incus disk device so finished containers have no lingering host mount.
- **Download Resilience (`DOWNLOAD_RETRIES`, `DOWNLOAD_RETRY_DELAY`):**
  - All network download steps (`incus init`, all `dnf install` calls, `rpm --import`, `curl`, and `git clone`) are wrapped in `retry_cmd` with exponential backoff (`DOWNLOAD_RETRIES=5`, initial `DOWNLOAD_RETRY_DELAY=5`s doubling up to 60s). Because DNF5 retains partially downloaded RPMs in `/var/cache/libdnf5`, retrying an interrupted `dnf install` resumes without re-downloading completed packages.
- **Test Suite (`tests/`):**
  - `setup-fedora-kde-rdp.sh` is sourceable (`main "$@"` is guarded by `[[ "${BASH_SOURCE[0]}" == "$0" ]]`), so unit tests directly `source` it to exercise `parse_args`, `validate_inputs`, `normalize_pci_addr`, `resolve_authorized_keys`, `resolve_gpu_specs`, and `resolve_vaapi_support`.
  - Run `./tests/run-tests.sh` (or `--unit-only`, `--integration-only --container <name>`).
  - **Git hooks (`.githooks/`):** Enable with `git config core.hooksPath .githooks`. `.githooks/pre-commit` runs `./lint.sh --check` and `./tests/run-tests.sh --unit-only` to block unformatted or failing commits; `.githooks/post-commit` runs `./lint.sh --check` and exits non-zero if lint fails.
  - Slow/heavy integration tests are opt-in: `--with-rdp-visual` (launches `tests/helpers/quadrant-test.qml` fullscreen in Plasma and verifies live 4-quadrant color switching + `RDPEDISP` dynamic resize `1280x720 -> 1600x900` via headless `libfreerdp3` client `tests/helpers/rdp-visual-test.c`; requires `freerdp-devel` on host), `--with-reboot` (boot persistence across `incus restart`), `--with-docker-run` (`docker run --rm hello-world`), or `--all`.
  - Integration groups can be opted out for faster targeted runs via `--skip-krdp`, `--skip-ssh`, `--skip-proxies`, `--skip-dev-tools`, `--skip-vscode`, `--skip-docker`, and `--skip-gpu`. Any test whose host prerequisite is unavailable is automatically skipped with an explicit reason.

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

# Check hardened sshd config, boot status, and listening services (ports 22 and 3389)
incus exec <container> -- sshd -T | grep -iE '^(port|permitrootlogin|pubkeyauthentication|passwordauthentication|kbdinteractiveauthentication|authenticationmethods) '
incus exec <container> -- systemctl is-enabled sshd.service
incus exec <container> -- ss -tlnp | grep -E ':(22|3389)\b'

# Check dev tools & ssh-agent (when --no-dev-tools is not passed)
incus exec <container> -- su - <username> -c 'echo "$SSH_AUTH_SOCK" && ssh-add -l || true'
incus exec <container> -- su - <username> -c 'git --version && rustc --version && cargo --version && gcc --version | head -n 1 && fastfetch'
```

## Managing the Password & Services

RDP authenticates directly against the container user's Linux password via PAM (`SystemUserEnabled=true` in `~/.config/krdpserverrc`). To change it later, use `passwd` inside the container (no service restart is required):

```bash
incus exec <container> -- passwd <username>
```

Restart the KRdp user service (e.g., after editing `~/.config/krdpserverrc`):

```bash
incus exec <container> -- systemctl --user -M <username>@ restart app-org.kde.krdpserver.service
```

Inspect Plasma, portal, and KRdp logs inside the container:

```bash
incus exec <container> -- su - <username> -c \
  'XDG_RUNTIME_DIR=/run/user/$(id -u) journalctl --user -u plasma-headless-session.service -u plasma-xdg-desktop-portal-kde.service -u app-org.kde.krdpserver.service -f'
```

## Removing the `lxc/incus#4543` Workaround Later

All code for the [lxc/incus#4543](https://github.com/lxc/incus/issues/4543) workaround (auto-applied on NVIDIA containers for Incus `>= 7.7.0` and `< 7.8`, opt-out via `--no-workaround-incus-4543`) in `setup-fedora-kde-rdp.sh` is fenced between `# >>> BEGIN WORKAROUND: lxc/incus#4543` and `# <<< END WORKAROUND: lxc/incus#4543` markers (default variables, CLI flag cases, version check + `apply_incus_issue_4543_workaround()`, and call site).

Once no supported host runs an affected Incus version:

1. Delete those four marked sections (and the `--no-workaround-incus-4543` / `--workaround-incus-4543` help lines) from `setup-fedora-kde-rdp.sh`.
2. Optionally remove the workaround `unix-char` devices from existing containers:
   ```bash
   for d in nvidiactl nvidia-uvm nvidia-uvm-tools nvidia-modeset nvidia-cap1 nvidia-cap2; do
     incus config device remove <container> "incus-4543-${d}" 2>/dev/null || true
   done
   ```

> **Note for host reboots with CUDA:** On some NVIDIA hosts, `/dev/nvidia-uvm` is not created until `nvidia_uvm` is initialized after boot. Running `nvidia-modprobe -u -c=0` via a host boot service (ordered `Before=incus-startup.service`) ensures `/dev/nvidia-uvm` exists before auto-started containers boot.

## Removing the `kpipewire-vulkan` Workaround Later

All code for `--workaround-kpipewire-vulkan` (local FFmpeg-git build in `/usr/local/ffmpeg-git` + [`raldone01/kpipewire` `vulkan-video-encoding-upstream`](https://github.com/raldone01/kpipewire/tree/vulkan-video-encoding-upstream), `auto`-enabled when a hardware Vulkan GPU is passed through, with optional `--kpipewire-vulkan-repo`, `--kpipewire-vulkan-branch`, and `--kpipewire-vulkan-path` overrides) in `setup-fedora-kde-rdp.sh` and `tests/test-integration.sh` is fenced between `# >>> BEGIN WORKAROUND: kpipewire-vulkan` and `# <<< END WORKAROUND: kpipewire-vulkan` markers.

Once upstream Fedora FFmpeg and `kpipewire` ship Vulkan Video encoding:

1. Delete the marked sections (and the `--workaround-kpipewire-vulkan` / `--kpipewire-vulkan-*` help/summary lines) from `setup-fedora-kde-rdp.sh` and `tests/test-integration.sh`.
2. On existing containers, revert to Fedora's packaged `kpipewire`:
   ```bash
   incus exec <container> -- bash -c 'systemctl disable --now kpipewire-vulkan-ldconfig.service 2>/dev/null || true; rm -rf /etc/systemd/system/kpipewire-vulkan-ldconfig.service /usr/local/ffmpeg-git /etc/ld.so.conf.d/00-kpipewire-vulkan.conf /usr/local/lib64/libKPipeWire* && systemctl daemon-reload && ldconfig'
   incus exec <container> -- systemctl --user -M <username>@ restart app-org.kde.krdpserver.service
   ```
