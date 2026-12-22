# Test suite

The unit tests run without Ansible or Incus. For the live scenarios, install
the [controller prerequisites](../README.md#2-check-the-controller) and use
a virtual environment from the repository root.

```bash
python3 -m venv .venv
source .venv/bin/activate
pip install -r tests/requirements.txt
./tests/run-tests.sh --unit-only
./tests/run-tests.sh --ansible
./tests/run-tests.sh --all --rpm-cache
```

The Ansible check uses a static test inventory for syntax checks and offline
lint. The pre-commit hook runs it when Ansible and ansible-lint are installed.

## Molecule scenarios

Run one scenario with `molecule test -s adoption` or
`./tests/run-tests.sh --adoption`. Each scenario uses the actual Incus
connection and runs the production site playbook twice. Molecule fails if the
second run reports changes.

| Scenario | What it exercises |
| --- | --- |
| default | Fresh development desktop, SSH, limits, ACLs, Docker, VS Code, visual RDP, logout and reboot |
| minimal | Desktop without development tools, Docker, VS Code or GPU, including lazy SSH agent activation |
| adoption | Inspect and adopt a guest without a manifest, reject duplicate enrollment, preserve credentials and user preferences |
| drift | Preview missing packages, changed service settings, removed policies and a disabled socket, then repair and preview again |
| fleet | Two different resolutions, unmanaged and stopped guests, and isolation of a malformed manifest |
| vulkan | Build the FFmpeg fix branch and KPipeWire, check idempotence, restart and inspect KRdp library mappings |

The full run provisions a development guest and a stopped minimal seed.
Each remaining scenario gets a disposable copy. The fleet scenario uses
five guests at once. Allow space for Fedora packages and the source build.
Individual scenarios also work without a seed. Molecule limits inventory to
randomly named fixtures and destroys them after testing. If interrupted,
use `molecule destroy -s NAME` in the same Incus project. The optional RPM
cache is retained between runs.

## Standalone integration tests

With custom setup arguments, an existing container, `--integration-only`,
`--keep-container` or individual probe flags, the runner uses the standalone
shell probes. In this mode `--all` enables all slow probes on that guest.
Hardware-specific checks report skips when prerequisites are unavailable.

### Standard suite (unit + integration on an ephemeral container)

```bash
./tests/run-tests.sh

# Speed up repeated test runs by caching downloaded Fedora RPMs locally in .rpm-cache/ (gitignored):
./tests/run-tests.sh --rpm-cache
```

Provisions a temporary Fedora Incus container (with SSH key, RDP/SSH host proxies, CPU/memory/storage limits, and `--egress-only`), runs all fast integration checks, and deletes the container automatically on exit.

### Slow probes on a single guest

```bash
./tests/run-tests.sh --integration-only --all
```

Enables all opt-in tests:
- `--with-rdp-visual` — launches [`helpers/quadrant-test.qml`](helpers/quadrant-test.qml) fullscreen in Plasma and verifies live 4-quadrant painting + `RDPEDISP` dynamic resize (`1280x720 -> 1600x900`) via [`helpers/rdp-visual-test.c`](helpers/rdp-visual-test.c)
- `--with-docker-run` — pulls and runs `hello-world` (and on NVIDIA hosts, runs `nvidia-smi` and [`helpers/cuda-vector-add.cu`](helpers/cuda-vector-add.cu) inside a nested Docker container with `--gpus all`)
- `--with-reboot` — restarts the container with `incus restart` and verifies `sshd` (`:22`) and `krdpserver` (`:3389`) come back up automatically

### Running on an NVIDIA / CUDA / Vulkan Video host

```bash
# Full test suite including CUDA compilation, GPU kernel execution, nested Docker --gpus all,
# and KRdp Vulkan Video (auto-enabled when a hardware Vulkan GPU is passed through):
./tests/run-tests.sh --integration-only --all

# Skip the custom FFmpeg-git + kpipewire Vulkan build (use stock Fedora kpipewire):
./tests/run-tests.sh --all -- --no-workaround-kpipewire-vulkan

# Test with a custom local kpipewire checkout or custom repo/branch:
./tests/run-tests.sh --all -- --kpipewire-vulkan-path /path/to/kpipewire

# Fast targeted GPU + CUDA + Docker run (skipping RDP visual & reboot):
./tests/run-tests.sh --integration-only --with-docker-run --skip-dev-tools --skip-vscode
```

### Running on a VM / Virtio-GPU host with explicit VA-API render node

```bash
./tests/run-tests.sh --all -- --vaapi /dev/dri/renderD128
```

### Testing an existing container (without re-provisioning)

```bash
./tests/run-tests.sh --integration-only --container fedora-kde-rdp --user kdeuser

# Include --with-rdp-visual or KRdp Vulkan Video probe against an existing container:
./tests/run-tests.sh --integration-only --container fedora-kde-rdp --user kdeuser --password '<pass>' --with-rdp-visual
```

### Debugging a failed run (keep the ephemeral container)

```bash
./tests/run-tests.sh --all --keep-container
```

### Skipping specific integration groups for faster iteration

```bash
./tests/run-tests.sh --integration-only \
  --skip-krdp \
  --skip-ssh \
  --skip-proxies \
  --skip-limits \
  --skip-dev-tools \
  --skip-vscode \
  --skip-docker \
  --skip-gpu
```

## Passing Extra Flags to `setup-fedora-kde-rdp.sh`

Anything after `--` is forwarded directly to `setup-fedora-kde-rdp.sh` when provisioning an ephemeral test container:

```bash
./tests/run-tests.sh -- --no-vscode --no-dev-tools
./tests/run-tests.sh -- --cpu 4 --memory 8GiB --memlock 200GiB --storage 50GiB --egress-only
./tests/run-tests.sh --all -- --workaround-kpipewire-vulkan
```

## Host Prerequisites for Optional Tests

| Test | Host Prerequisite |
| --- | --- |
| Integration suite | `incus` CLI & running Incus daemon (`incus-admin` group) |
| Live SSH client checks | `ssh` and `ssh-keygen` |
| Hardware Vulkan check | `/dev/dri/renderD*` and `vulkaninfo` reporting a non-CPU GPU |
| NVIDIA GPU & CUDA checks | Host NVIDIA GPU + `nvidia-container-cli` (`nvidia-container-toolkit`) |
| KRdp Vulkan Video check | Host GPU advertising `VK_KHR_video_encode_h264` in `vulkaninfo` + `freerdp-devel` |
| Headless RDP visual & resize | `gcc`, `pkg-config`, and FreeRDP 3 headers (`sudo dnf install -y freerdp-devel`) |

## Layout

- [`run-tests.sh`](run-tests.sh) — Main entry point (unit + integration)
- [`test-unit.sh`](test-unit.sh) — Fast CLI parsing, validation, GPU/VA-API resolution, KWin scaling and KWallet tests
- [`test-integration.sh`](test-integration.sh) — Entry point for the [live probes](integration/)
- [`lib.sh`](lib.sh) — Shared assertion and summary helpers
- [`helpers/quadrant-test.qml`](helpers/quadrant-test.qml) — Fullscreen 4-quadrant color-switching QML app for RDP visual testing
- [`helpers/rdp-visual-test.c`](helpers/rdp-visual-test.c) — Headless FreeRDP 3 client for 4-quadrant visual/resize verification and H.264 GFX probing
- [`helpers/cuda-vector-add.cu`](helpers/cuda-vector-add.cu) — CUDA vector-add kernel compiled with `nvcc` and executed on the GPU (directly and inside nested Docker)
