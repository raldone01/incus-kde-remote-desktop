# Fedora Incus Remote KDE Plasma Wayland Desktop (RDP)

Provision a Fedora Incus container running a headless KDE Plasma 6 Wayland desktop over RDP (container port `3389` via KDE's native `krdpserver`) and key-only OpenSSH (container port `22`), with optional host port proxying, dynamic window resizing, isolated Docker, hardware Vulkan/VA-API passthrough, dev/build tools, and optional NVIDIA GPU + CUDA support.

## Quick Start

### 1. Set up Incus (if not already installed)

On a Fedora host:

```bash
sudo dnf install -y incus incus-client ansible
grep -q '^root:' /etc/subuid || echo 'root:1000000:1000000000' | sudo tee -a /etc/subuid
grep -q '^root:' /etc/subgid || echo 'root:1000000:1000000000' | sudo tee -a /etc/subgid
sudo systemctl enable --now incus.socket incus.service
sudo incus admin init --minimal
sudo usermod -aG incus-admin "$USER"

# Allow container DHCP/DNS on Fedora's firewalld
sudo firewall-cmd --zone=trusted --change-interface=incusbr0 --permanent
sudo firewall-cmd --reload

# Activate the new incus-admin group in your current shell (or log out and back in)
newgrp incus-admin
```

### 2. Check the controller

Run from a full checkout. Keep the script and the adjacent `lib/` and `ansible/` directories
together. The host needs Python 3, Ansible Core 2.19 or newer and the `community.general.incus`
connection plugin. Creation bootstraps Python 3 and the Fedora DNF5 bindings inside the guest.
No SSH keys or Ansible installation in the guest are needed for maintenance.

```bash
ansible-doc -t connection community.general.incus
# If using ansible-core without the collection
ansible-galaxy collection install -r ansible/requirements.yml
```

See [Maintaining desktops](#maintaining-desktops) for existing containers.

### 3. Create a container

```bash
# Default: container 'fedora-kde-rdp', user 'kdeuser', HD (1920x1080),
# RDP on container:3389 and key-only SSH on container:22 (no host ports proxied)
./setup-fedora-kde-rdp.sh -k ~/.ssh/id_ed25519.pub

# Expose RDP and SSH on host ports and install multiple SSH authorized keys
./setup-fedora-kde-rdp.sh -n work-4k -u alice -r 4k -s 2 \
  -k ~/.ssh/id_ed25519.pub \
  -k "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAA... alice@laptop" \
  --proxy-rdp-host-port 3389 --proxy-ssh-host-port 2222

# Specific NVIDIA GPU (index, PCI address, or UUID)
./setup-fedora-kde-rdp.sh -n ml-box -u dev -r 4k -k ~/.ssh/id_ed25519.pub --gpu nvidia:0

# Bind optional host proxies to localhost only (ideal when connecting exclusively via SSH tunnel)
./setup-fedora-kde-rdp.sh -n work-kde -u alice -r hd -k ~/.ssh/id_ed25519.pub \
  -l 127.0.0.1 --proxy-rdp-host-port 3389 --proxy-ssh-host-port 2222
```

The script will prompt you for the container user's password (used for both Linux login/`sudo` and RDP via KRdp PAM authentication — no plaintext password file is stored on disk). SSH requires public key authentication (`PermitRootLogin no`, password auth disabled).

### 4. Connect from another machine via SSH tunnel

Forward a local port on your client machine to the container's RDP port (either via `--proxy-rdp-host-port 3389` on the host, or directly to `<container-ip>:3389` over SSH):

```bash
# Linux / macOS / Windows (PowerShell or Git Bash)
# Uses local port 13389 to avoid conflicting with a local RDP service (e.g., on Windows)
# If using --proxy-rdp-host-port 3389:
ssh -N -L 13389:127.0.0.1:3389 <host-user>@<incus-host>

# Or without a host proxy, forward directly to the container's IP:
ssh -N -L 13389:<container-ip>:3389 <host-user>@<incus-host>
```

Keep that terminal open while your RDP session is active.

### 5. Open your RDP client

Connect to **`localhost:13389`** using the container `<username>` and password you set during setup:

- **Remmina (Linux):** Protocol `RDP`, Server `localhost:13389`, enter username/password, and set Resolution to **Use client resolution** (enable dynamic resolution so the Plasma desktop resizes with the window).
- **KRDC (KDE):** Connect to `rdp://localhost:13389` and enable dynamic resolution in session settings.
- **FreeRDP (`xfreerdp`):**
  ```bash
  xfreerdp /v:127.0.0.1:13389 /u:<username> /from-stdin:force /dynamic-resolution /cert:tofu

  # If your local FreeRDP build lacks an OpenH264 decoder, add /gfx:progressive:
  xfreerdp /v:127.0.0.1:13389 /u:<username> /from-stdin:force /dynamic-resolution /gfx:progressive /cert:tofu
  ```
- **Windows Remote Desktop (`mstsc`) / Windows App (macOS):** Connect to `localhost:13389` and accept the self-signed certificate on first login. Because KRdp PAM authentication uses TLS without NLA, Windows `mstsc` requires credentials to be entered/saved ahead of time before connecting.

### 6. Delete the container

When you no longer need the container, stop and remove it with:

```bash
incus delete -f <container-name>
# e.g. for the default container name:
incus delete -f fedora-kde-rdp
```

## Features

- **Configurable container name, username, and resolution** (`hd` / `1920x1080`, `4k` / `3840x2160`, or custom `WIDTHxHEIGHT`, plus Wayland scaling)
- **Dynamic RDP window resizing** via `krdpserver` RDPEDISP (`DisplayControl`), always starting on boot (container port `3389`)
- **Hardened OpenSSH server (`sshd`)** always starting on boot (container port `22`) with root login disabled, public-key-only auth, and repeatable `-k, --authorized-key` provisioning
- **Optional host port proxying** via `--proxy-rdp-host-port` and `--proxy-ssh-host-port` (with `-l, --listen-address`)
- **Full-featured KDE Plasma 6 Wayland desktop** with KWallet (`kf6-kwallet`, `kwalletmanager5`, `pam-kwallet` — default `kdewallet` pre-initialized with the user's account password), Discover (PackageKit, Flatpak/Flathub, KNS), Dolphin (KIO plugins, thumbnails, admin & embedded terminal), Konsole, Kate, Spectacle, Ark, Gwenview, Okular, System Monitor, KCalc, and standard Plasma applets & portals
- **Standard non-floating KDE Plasma taskbar** (`Floating: Disabled` by default; still customizable later)
- **Host timezone sync** (`--no-host-timezone` to opt out): automatically detects the host IANA timezone and configures the container's `/etc/localtime` (`timedatectl set-timezone`) before Plasma starts so the desktop clock and services match the host
- **Isolated Docker inside the container** (`moby-engine`, `docker-cli`, `docker-compose`, `docker-buildx`), completely separate from the host
- **Hardware Vulkan, VA-API & GPU passthrough** (`--gpu`, `--vaapi`) supporting Virtio-GPU Venus, AMD (`mesa-va-drivers-freeworld`), Intel (`intel-media-driver`), and specific NVIDIA GPUs (`nvidia:<index|pci|uuid>`, plus `libva-nvidia-driver`) for KRdp hardware encoding where supported
- **CUDA toolkit, `nvtop` & nested Docker GPU runtime** installed cleanly without conflicting host driver packages
- **SSH agent** is available even with `--no-dev-tools`. Fedora starts it on demand through `ssh-agent.socket`. Plasma and Bash use the user socket and preserve forwarded agents. The guest SSH client defaults to `AddKeysToAgent yes` for all hosts. Override it per host in `~/.ssh/config`.
- **Dev & build toolchain** (`--no-dev-tools` to opt out): `git`, `fastfetch`, `htop`, `uv`, `conda`/`mamba`, Rust (`rust`, `cargo`, `clippy`, `rustfmt`, `rust-analyzer`, `rust-src`, with `~/.cargo/bin` on `PATH`), Node.js, `npm`, and `nvm` (default LTS Node via `nvm` + system `nodejs`/`nodejs-npm`, with global `npm` binaries on `PATH` in shells and Plasma sessions), and standard C/C++ build tools (`gcc`, `g++`, `clang`, `lld`, `make`, `cmake`, `ninja`, `meson`, autotools, `pkg-config`, `gdb`, `strace`, `openssl-devel`)
- **Visual Studio Code** (`--no-vscode` to opt out): installed from Microsoft's official Fedora RPM repository
- **Google Antigravity** (`--antigravity` opt-in): installs the official Linux Antigravity App (`/opt/antigravity`, `/usr/local/bin/antigravity`, extracted app icon, and desktop launcher) plus the Antigravity CLI (`agy`) for the container user
- **Web browsers** (`--browsers` opt-in): installs Chromium, Firefox, and Google Chrome (`google-chrome-stable` on `x86_64`)
- **Non-free FFmpeg & codecs** (`--nonfree-ffmpeg` opt-in): enables RPM Fusion Free & Nonfree, swaps `ffmpeg-free` for full `ffmpeg`, and installs `x264`, `x265`, `fdk-aac`, `lame`, `opus-tools`, `svt-av1`, and GStreamer codec plugins (`bad-freeworld`, `ugly`, `libav`, `openh264`)
- **Automatic `lxc/incus#4543` workaround** (`--no-workaround-incus-4543` to opt out): automatically applied on NVIDIA containers when host Incus version is `>= 7.7.0` and `< 7.8`, surviving container restarts and host reboots

## Updating Antigravity and VS Code

Close Antigravity and run this on the Incus host with the container running.
Replace `fedora-kde-rdp` with its name. For a custom desktop user, append the
username after the container name (default `kdeuser`).

```bash
./setup-fedora-kde-rdp.sh --update-antigravity fedora-kde-rdp
```

This downloads the latest desktop app again, refreshes the launcher and
reruns Google's CLI installer for that user. It works on existing containers
with Antigravity installed and skips the rest of provisioning.

VS Code uses Microsoft's enabled RPM repository, so a normal DNF upgrade
includes it. To update just VS Code and its required dependencies from the host, run

```bash
incus exec fedora-kde-rdp -- dnf upgrade --refresh -y code
```

## Prerequisites

- Incus installed and initialized on the host (`incus` CLI accessible by your user, e.g., member of `incus-admin`)
- On Fedora hosts using `firewalld`, `incusbr0` in the `trusted` zone so containers get DHCP/DNS
- Host `/dev/dri` GPU render node for KWin OpenGL/EGL compositing and hardware Vulkan passthrough
- On NVIDIA hosts using `--gpu nvidia` / `--gpu nvidia:<sel>`: host NVIDIA driver and `nvidia-container-cli` (`libnvidia-container` / `nvidia-container-toolkit`) installed on the host

## Options

| Flag | Environment Variable | Default | Description |
| --- | --- | --- | --- |
| `-n, --name` | `CONTAINER_NAME` | `fedora-kde-rdp` | Incus container name |
| `-u, --user` | `USERNAME` | `kdeuser` | Linux and RDP username inside the container |
| `-k, --authorized-key` | `SSH_AUTHORIZED_KEYS` | *(none)* | Repeatable SSH public key string or path to `.pub`/`authorized_keys` file to install in `~/.ssh/authorized_keys` |
| `-r, --resolution` | `RESOLUTION` | `hd` | Initial resolution: `hd` (`1920x1080`), `4k` (`3840x2160`), or `WIDTHxHEIGHT` |
| `-s, --scale` | `SCALE` | `1` | Wayland display scale factor |
| `--proxy-rdp-host-port` | `PROXY_RDP_HOST_PORT` | *(none)* | Optional host TCP port proxied to container RDP (`3389`) via an Incus proxy device |
| `--proxy-ssh-host-port` | `PROXY_SSH_HOST_PORT` | *(none)* | Optional host TCP port proxied to container SSH (`22`) via an Incus proxy device |
| `-l, --listen-address` | `LISTEN_ADDRESS` | `0.0.0.0` | Host bind address for optional host proxy devices |
| `--cpu <limit>` | `CPU_LIMIT` | *(unlimited)* | Incus CPU limit (`limits.cpu`), e.g. `4`, `0-3`, or `0,2-3` |
| `--memory <limit>` | `MEMORY_LIMIT` | *(unlimited)* | Incus memory limit (`limits.memory`), e.g. `8GiB`, `4096MiB`, or `50%` |
| `--tmpfs-size <size>` | `TMPFS_SIZE` | `auto` | Guest `/tmp` size. Use `auto` (RAM/8), a positive whole number of MiB or GiB, or `unlimited` |
| `--memlock <limit>` | `MEMLOCK_LIMIT` | *(container default)* | Incus kernel memlock limit (`limits.kernel.memlock`): bytes (e.g. `214748364800`), size with unit (e.g. `200GiB`, converted to bytes), `unlimited`, or `soft:hard` |
| `--storage <size>` | `STORAGE_LIMIT` | *(unlimited)* | Incus root disk storage quota (`root size`), e.g. `40GiB` or `100GB` |
| `--egress-only` / `--no-egress-only` | `EGRESS_ONLY=true\|false` | `false` | Attach / skip a host-enforced Incus Network ACL (`egress-public-only`) blocking egress to private/non-public IPv4 & IPv6 ranges while allowing public internet egress and inbound SSH/RDP |
| `--gpu <spec>` | `GPU_SPEC` | `all` | Repeatable/comma-separated GPU passthrough: `all`, `none`, `nvidia`, `nvidia:<idx\|pci\|uuid>`, `pci:<addr>`, `id:<N>` |
| `--no-gpu` | — | — | Alias for `--gpu none` |
| `--vaapi <spec>` | `VAAPI_SPEC` | `auto` | VA-API hardware video acceleration: `auto` (detect attached host accelerators), `/dev/dri/renderD<N>` (also pass through a specific render node), or `none` |
| `--no-vaapi` | — | — | Alias for `--vaapi none` |
| `--docker` / `--no-docker` | `INSTALL_DOCKER=true\|false` | `true` | Install / skip isolated Docker inside the container |
| `--cuda` / `--no-cuda` | `INSTALL_CUDA=auto\|true\|false` | `auto` | Install / skip NVIDIA support tools (`cuda-toolkit`, `nvtop`, and `nvidia-container-toolkit` when Docker is enabled); `auto` enables when an NVIDIA GPU is passed through |
| `--dev-tools` / `--no-dev-tools` | `INSTALL_DEV_TOOLS=true\|false` | `true` | Install / skip dev & build tools (`git`, `fastfetch`, `htop`, `uv`, `conda`/`mamba`, Rust, Node.js/`npm`/`nvm`, and standard C/C++ build tools) |
| `--vscode` / `--no-vscode` | `INSTALL_VSCODE=true\|false` | `true` | Install / skip Visual Studio Code inside the container |
| `--antigravity` / `--no-antigravity` | `INSTALL_ANTIGRAVITY=true\|false` | `false` | Opt-in install / skip of Google Antigravity App (`/opt/antigravity` + desktop launcher) and Antigravity CLI (`agy`) |
| `--browsers` / `--no-browsers` | `INSTALL_BROWSERS=true\|false` | `false` | Opt-in install / skip of Chromium, Firefox, and Google Chrome (`google-chrome-stable` on `x86_64`) |
| `--nonfree-ffmpeg` / `--no-nonfree-ffmpeg` | `INSTALL_NONFREE_FFMPEG=true\|false` | `false` | Opt-in swap of `ffmpeg-free` for RPM Fusion full `ffmpeg` plus `x264`, `x265`, `fdk-aac`, `lame`, `opus-tools`, `svt-av1`, and GStreamer codec plugins |
| `--workaround-incus-4543` / `--no-workaround-incus-4543` | `WORKAROUND_INCUS_4543=auto\|true\|false` | `auto` | Force-enable / opt out of the automatic [lxc/incus#4543](https://github.com/lxc/incus/issues/4543) workaround (auto-applied on NVIDIA containers for Incus `>= 7.7.0` and `< 7.8`) |
| `--workaround-kpipewire-vulkan` / `--no-workaround-kpipewire-vulkan` | `WORKAROUND_KPIPEWIRE_VULKAN=auto\|true\|false` | `auto` | Build local FFmpeg from [raldone01/FFmpeg](https://code.ffmpeg.org/raldone01/FFmpeg.git) branch `fix/scale-vulkan-output-size` (override with `KPIPEWIRE_VULKAN_FFMPEG_REPO` and `KPIPEWIRE_VULKAN_FFMPEG_BRANCH`) (`/usr/local/ffmpeg-git`) and `kpipewire` from [`raldone01/kpipewire` (`vulkan-video-encoding-upstream`)](https://github.com/raldone01/kpipewire/tree/vulkan-video-encoding-upstream) linked against it into `/usr/local/lib64` for Vulkan Video hardware encoding; `auto` enables when a hardware Vulkan GPU is passed through |
| `--kpipewire-vulkan-repo <url\|dir>` | `KPIPEWIRE_VULKAN_REPO` | `https://github.com/raldone01/kpipewire.git` | Enable `--workaround-kpipewire-vulkan` using a custom `kpipewire` git repository URL or local host directory |
| `--kpipewire-vulkan-branch <name>` | `KPIPEWIRE_VULKAN_BRANCH` | `vulkan-video-encoding-upstream` | Enable `--workaround-kpipewire-vulkan` using a custom `kpipewire` git branch |
| `--kpipewire-vulkan-path <dir\|sub>` | `KPIPEWIRE_VULKAN_PATH` | *(none)* | Enable `--workaround-kpipewire-vulkan` using a local host `kpipewire` source directory or a relative subdirectory inside `--kpipewire-vulkan-repo` |
| `--fedora-version` | `FEDORA_VERSION` | `45` | Fedora release tag from `images:` |
| `--host-timezone` / `--no-host-timezone` | `HOST_TIMEZONE=true\|false` | `true` | Pass / skip passing the host timezone to the container (syncs container timezone via `timedatectl set-timezone` / `/etc/localtime` symlink before services start) |
| `--rpm-cache` / `--no-rpm-cache` | `RPM_CACHE=true\|false` | `false` | Enable / disable local host cache for Fedora RPMs & DNF5 metadata (`<repo>/.rpm-cache/fedora-<ver>`, gitignored); attached during provisioning and detached afterward |
| `--rpm-cache-dir <dir>` | `RPM_CACHE_DIR` | `<repo>/.rpm-cache` | Enable `--rpm-cache` using a custom host directory (per-release `fedora-<ver>` subdir is created inside) |
| `--recreate` / `--no-recreate` | `RECREATE=true\|false` | `false` | Delete / keep an existing container with the same name (deletion happens after the password prompt) |
| `--print-command` | — | `false` | Print the full command with all effective options explicitly written out as overrides and exit without modifying anything |

## More Documentation

See [docs/developer-notes.md](docs/developer-notes.md) for internal architecture details, in-container verification commands (`vulkaninfo`, `docker`, `nvcc`), password/service management, and instructions for removing the `lxc/incus#4543` workaround once patched upstream.

## Maintaining desktops

New desktops automatically store their effective settings in
`/etc/incus-kde.json` (root, mode 0600). The file travels with the guest.
Incus remains the source of truth for devices, limits and proxies. There is
no inventory file to maintain on the host.

### Run Ansible directly

From the repository root, `ansible.cfg` selects the dynamic Incus inventory.
It reads the CLI's current remote and project. Check the target list first.
The inventory includes running containers, including candidates for adoption.
The maintenance play skips guests without a manifest.

```bash
ansible-inventory --graph
ansible-playbook ansible/adopt.yml --limit work-4k
ansible-playbook ansible/adopt.yml --limit work-4k -e enroll=true
ansible-playbook ansible/site.yml --limit work-4k --check --diff
ansible-playbook ansible/site.yml --limit work-4k
ansible-playbook ansible/site.yml --tags krdp,policy
ansible-playbook ansible/site.yml --tags upgrade --check
```

For adoption corrections, pass e.g.
`-e '{"desktop_overrides":{"scale":1.5,"dev_tools":false}}'` on both runs.
Adoption requires a single exact name. Omit `--limit` on the maintenance
play to target every enrolled running container. Use `-f 2` to cap concurrency
or `-e desktop_batch=1` for one-at-a-time rollout that stops on failure.
Use the launcher for creation. It resolves host hardware, creates the instance,
prepares temporary credentials and invokes `ansible/create.yml` for the guest.

### Adopt a running desktop created by an earlier script

```bash
./setup-fedora-kde-rdp.sh --inspect work-4k
# Example correction. Use the same overrides when adopting.
./setup-fedora-kde-rdp.sh --inspect work-4k --set scale=1.5 --set dev_tools=false
./setup-fedora-kde-rdp.sh --adopt work-4k --set scale=1.5 --set dev_tools=false
incus exec work-4k -- cat /etc/incus-kde.json
```

Inspection reads live settings without writing. Adoption repeats detection
and creates only the manifest. It refuses to overwrite an existing one.
To change settings later, edit that file as root inside the container.
Use JSON booleans. Review package guesses, especially if you added or removed
software manually. Scale records the initial or observed setting. Updates
leave the user's live scale and KWin output preferences alone.

### Limit temporary storage

New desktops and normal updates limit a tmpfs mounted at `/tmp` to one eighth
of the RAM visible inside the guest, rounded down to whole MiB (minimum 1 MiB).
An 8 GiB guest gets a 1 GiB ceiling. This does not reserve RAM.
The limit persists across reboots. Run an update after changing the Incus
memory limit to recalculate it.

Choose a size during creation with `--tmpfs-size`. For example,

```bash
./setup-fedora-kde-rdp.sh -n work -u alice --tmpfs-size 2GiB
./setup-fedora-kde-rdp.sh -n build -u alice --tmpfs-size unlimited
```

The launcher records these choices in the guest manifest as `2048` and `0`
respectively. Omitting the flag or passing `--tmpfs-size auto` leaves the
field absent so updates can recalculate the limit.

To override the default, add `"tmpfs_size_mib": 512` to the JSON object in
`/etc/incus-kde.json` inside the guest. Remove that field to restore automatic
sizing. Existing manifests need no edits. For adoption, use
`--set tmpfs_size_mib=512`.

```bash
./setup-fedora-kde-rdp.sh --update work-4k --tags tmpfs --check --diff
./setup-fedora-kde-rdp.sh --update work-4k --tags tmpfs
incus exec work-4k -- df -h /tmp
```

Set `"tmpfs_size_mib": 0` for unlimited space on the tmpfs, or use
`--set tmpfs_size_mib=0` during adoption. This removes the filesystem size
cap immediately. The guest memory and inode limits still apply. To switch
back to automatic sizing or a fixed limit, update the guest and then restart
it. Linux needs a fresh mount to re-enable size accounting.

For finite limits the role resizes the live mount without clearing files.
If current use exceeds
the target, free space or increase the override and retry. Disk-backed
temporary directories and other filesystem types are left alone.

### Preview and apply

```bash
./setup-fedora-kde-rdp.sh --update work-4k --check --diff
incus snapshot create work-4k before-ansible
./setup-fedora-kde-rdp.sh --update work-4k
./setup-fedora-kde-rdp.sh --update work-4k --tags krdp,policy
./setup-fedora-kde-rdp.sh --update work-4k --tags ssh_agent
./setup-fedora-kde-rdp.sh --update-all --check --diff
./setup-fedora-kde-rdp.sh --update-all
# Preview and apply only RPM upgrades
./setup-fedora-kde-rdp.sh --update work-4k --tags upgrade --check --diff
./setup-fedora-kde-rdp.sh --update work-4k --tags upgrade
# Combine normal maintenance with RPM upgrades
./setup-fedora-kde-rdp.sh --update work-4k --tags all,upgrade
```

The `upgrade` role is opt-in for both `--update` and `--update-all`. It refreshes
DNF metadata and upgrades installed RPMs from all enabled repositories,
including third-party repositories. It stays on the current Fedora release
and does not reboot the guest. The `packages` tag only restores dependencies.
The development role accepts RPMs providing system Node.js and npm, including
versioned Fedora packages such as Node.js 26.

The default run also checks Git revisions for guests with
`kpipewire_vulkan: true`. The first run after migration builds once to establish
the revision record. Use `--tags vulkan` for just this role. For custom builds
supply the same source overrides for each run. See the [source build notes](docs/ansible-migration.md#vulkan-source-builds)
before updating a guest built from local files.

The default run installs missing RPMs and maintains SSH, Docker when selected,
Plasma and KRdp units, KRdp PAM settings, polkit rules and development
environment files. Review the diff for edits to those files, including
`krdpserverrc`. Log out of Plasma or restart the guest to activate session
changes. Check mode may refresh package metadata. It cannot predict every
dependency or service side effect.

Fleet runs use the current Incus remote and project. They skip stopped guests,
VMs and containers without a manifest, continue after individual errors and
return failure if any target failed. Review snapshot retention yourself.
To roll back, stop the guest and use `incus snapshot restore work-4k before-ansible`
then start it again. Restoring discards later changes on the guest root disk.

See the [migration plan and ownership table](docs/ansible-migration.md) for
inference rules, remaining bootstrap-only features and verification steps.

## Testing

See the [test suite](tests/README.md) for controller checks, Molecule scenarios and live desktop tests.
