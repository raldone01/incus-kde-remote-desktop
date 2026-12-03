# Fedora Incus Remote KDE Plasma Wayland Desktop (RDP)

Provision a Fedora Incus container running a headless KDE Plasma 6 Wayland desktop exposed over RDP (`3389`) via KDE's native `krdpserver` with dynamic window resizing, isolated Docker, hardware Vulkan passthrough, and optional NVIDIA GPU + CUDA support.

## Quick Start

### 1. Set up Incus (if not already installed)

On a Fedora host:

```bash
sudo dnf install -y incus incus-client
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

### 2. Create a container

```bash
# Default: container 'fedora-kde-rdp', user 'kdeuser', HD (1920x1080), port 3389
./setup-fedora-kde-rdp.sh

# Custom container name, username, and 4K resolution with 2x scaling
./setup-fedora-kde-rdp.sh -n work-4k -u alice -r 4k -s 2

# Specific NVIDIA GPU (index, PCI address, or UUID) with the Incus #4543 workaround
./setup-fedora-kde-rdp.sh -n ml-box -u dev -r 4k --gpu nvidia:0 --workaround-incus-4543

# Bind RDP to localhost only on the host (ideal when connecting exclusively via SSH tunnel)
./setup-fedora-kde-rdp.sh -n work-kde -u alice -r hd -l 127.0.0.1
```

The script will prompt you for the container user's password (used for both Linux login/`sudo` and RDP via KRdp PAM authentication — no plaintext password file is stored on disk).

### 3. Connect from another machine via SSH tunnel

Forward a local port on your client machine to port `3389` on the Incus host over SSH (no need to expose port `3389` on your firewall):

```bash
# Linux / macOS / Windows (PowerShell or Git Bash)
# Uses local port 13389 to avoid conflicting with a local RDP service (e.g., on Windows)
ssh -N -L 13389:127.0.0.1:3389 <host-user>@<incus-host>
```

Keep that terminal open while your RDP session is active.

### 4. Open your RDP client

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

### 5. Delete the container

When you no longer need the container, stop and remove it with:

```bash
incus delete -f <container-name>
# e.g. for the default container name:
incus delete -f fedora-kde-rdp
```

## Features

- **Configurable container name, username, and resolution** (`hd` / `1920x1080`, `4k` / `3840x2160`, or custom `WIDTHxHEIGHT`, plus Wayland scaling)
- **Dynamic RDP window resizing** via `krdpserver` RDPEDISP (`DisplayControl`)
- **Standard non-floating KDE Plasma taskbar** (`Floating: Disabled` by default; still customizable later)
- **Isolated Docker inside the container** (`moby-engine`, `docker-cli`, `docker-compose`, `docker-buildx`), completely separate from the host
- **Hardware Vulkan, VA-API & GPU passthrough** (`--gpu`, `--vaapi`) supporting Virtio-GPU Venus, AMD (`mesa-va-drivers-freeworld`), Intel (`intel-media-driver`), and specific NVIDIA GPUs (`nvidia:<index|pci|uuid>`, plus `libva-nvidia-driver`) for KRdp hardware encoding where supported
- **CUDA toolkit & nested Docker GPU runtime** installed cleanly without conflicting host driver packages
- **Removable `lxc/incus#4543` workaround switch** (`--workaround-incus-4543`) that survives container restarts and host reboots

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
| `-r, --resolution` | `RESOLUTION` | `hd` | Initial resolution: `hd` (`1920x1080`), `4k` (`3840x2160`), or `WIDTHxHEIGHT` |
| `-s, --scale` | `SCALE` | `1` | Wayland display scale factor |
| `-p, --port` | `RDP_PORT` | `3389` | Host TCP port exposed by the Incus proxy device |
| `-l, --listen-address` | `LISTEN_ADDRESS` | `0.0.0.0` | Host bind address for the Incus proxy device |
| `--gpu <spec>` | `GPU_SPEC` | `all` | Repeatable/comma-separated GPU passthrough: `all`, `none`, `nvidia`, `nvidia:<idx\|pci\|uuid>`, `pci:<addr>`, `id:<N>` |
| `--no-gpu` | — | — | Alias for `--gpu none` |
| `--vaapi <spec>` | `VAAPI_SPEC` | `auto` | VA-API hardware video acceleration: `auto` (detect attached host accelerators), `/dev/dri/renderD<N>` (also pass through a specific render node), or `none` |
| `--no-vaapi` | — | — | Alias for `--vaapi none` |
| `--no-docker` | `INSTALL_DOCKER=false` | `true` | Skip installing isolated Docker inside the container |
| `--no-cuda` | `INSTALL_CUDA=false` | `true` | Skip installing NVIDIA CUDA toolkit inside the container |
| `--workaround-incus-4543` | `WORKAROUND_INCUS_4543=true` | `false` | Work around [lxc/incus#4543](https://github.com/lxc/incus/issues/4543) (dynamic `unix-char` devices for NVIDIA non-card nodes) |
| `--fedora-version` | `FEDORA_VERSION` | `45` | Fedora release tag from `images:` |
| `--recreate` | — | — | Delete an existing container with the same name first |

## More Documentation

See [docs/developer-notes.md](docs/developer-notes.md) for internal architecture details, in-container verification commands (`vulkaninfo`, `docker`, `nvcc`), password/service management, and instructions for removing the `lxc/incus#4543` workaround once patched upstream.
