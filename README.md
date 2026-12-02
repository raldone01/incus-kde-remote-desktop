# Fedora Incus Remote KDE Plasma Wayland Desktop (RDP)

Provision a Fedora Incus container running a headless KDE Plasma 6 Wayland desktop exposed over the standard RDP port (`3389`) via KDE's native `krdpserver` with dynamic RDP window resizing.

## Features

- **Configurable container name & username** (`-n/--name`, `-u/--user`, or environment variables)
- **Wayland KDE Plasma 6 session** running on `kwin_wayland --virtual` with XWayland support
- **Configurable initial resolution**: HD (`1920x1080`), 4K (`3840x2160`), or any custom `WIDTHxHEIGHT`, plus configurable Wayland scale (`-s/--scale`)
- **Dynamic window resizing**: Uses `krdpserver --plasma --mode SharedAccess`, exposing RDPEDISP (`DisplayControl`) so KWin resizes the virtual display automatically when the RDP client window is resized
- **Interactive password prompt stored in the container**: Prompts for the RDP password without echoing it and stores it inside the container at `/home/<username>/.config/krdp/password.txt` (`chmod 600`)
- **Exposed on standard RDP port (`3389`)**: Attached via an Incus `proxy` device (`0.0.0.0:3389 -> 127.0.0.1:3389`)
- **Auto-starts on container boot**: Enabled via `loginctl enable-linger` and user systemd units (`plasma-headless-session.service` and `krdp-headless.service`)

## Prerequisites

- Incus installed and initialized on the host (`incus` CLI accessible by your user, e.g., member of `incus-admin`)
- On Fedora hosts using `firewalld`, `incusbr0` must be in the `trusted` zone so containers get DHCP/DNS
- Host `/dev/dri` GPU render node (automatically attached to the container for KWin OpenGL/EGL compositing and PipeWire screencasting)

## Usage

```bash
# Default: container 'fedora-kde-rdp', user 'kdeuser', HD (1920x1080), port 3389
./setup-fedora-kde-rdp.sh

# Custom container name, username, and HD resolution
./setup-fedora-kde-rdp.sh -n work-kde -u alice -r hd

# 4K resolution (3840x2160) with 2x Wayland scaling
./setup-fedora-kde-rdp.sh -n design-4k -u bob -r 4k -s 2

# Show all options
./setup-fedora-kde-rdp.sh --help
```

### Options

| Flag | Environment Variable | Default | Description |
| --- | --- | --- | --- |
| `-n, --name` | `CONTAINER_NAME` | `fedora-kde-rdp` | Incus container name |
| `-u, --user` | `USERNAME` | `kdeuser` | Linux and RDP username inside the container |
| `-r, --resolution` | `RESOLUTION` | `hd` | Initial resolution: `hd` (`1920x1080`), `4k` (`3840x2160`), or `WIDTHxHEIGHT` |
| `-s, --scale` | `SCALE` | `1` | Wayland display scale factor |
| `-p, --port` | `RDP_PORT` | `3389` | Host TCP port exposed by the Incus proxy device |
| `-l, --listen-address` | `LISTEN_ADDRESS` | `0.0.0.0` | Host bind address for the Incus proxy device |
| `--fedora-version` | `FEDORA_VERSION` | `45` | Fedora release tag from `images:` |
| `--no-gpu` | — | — | Skip attaching host `/dev/dri` GPU device |
| `--recreate` | — | — | Delete an existing container with the same name first |

## Connecting via RDP

### FreeRDP (`xfreerdp`)

```bash
# Standard connection with dynamic window resizing
xfreerdp /v:127.0.0.1:3389 /u:<username> /dynamic-resolution /cert:tofu

# If your local Fedora/FreeRDP client lacks OpenH264 decoding, use progressive GFX:
xfreerdp /v:127.0.0.1:3389 /u:<username> /dynamic-resolution /gfx:progressive /cert:tofu
```

### Remmina / KRDC / Windows Remote Desktop

Connect to `<host-ip>:3389` using `<username>` and the RDP password you entered during setup. Enable dynamic resolution in your client settings to have the Plasma desktop automatically match window resizes.

## Managing the Password & Services

The RDP password is stored inside the container at `/home/<username>/.config/krdp/password.txt` (mode `0600`). To change it later, edit that file and restart the KRdp user service:

```bash
incus exec <container> -- systemctl --user -M <username>@ restart krdp-headless.service
```

To inspect logs inside the container:

```bash
incus exec <container> -- journalctl --user -M <username>@ -u plasma-headless-session.service -u krdp-headless.service -f
```
