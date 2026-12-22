#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RUN_UNIT=true
RUN_INTEGRATION=true
INTEGRATION_ARGS=()
SCENARIO=""
FULL=false
CACHE=""
CUSTOM=false

usage() {
  cat <<EOF
Usage: $(basename "$0") [options] [-- <extra setup-fedora-kde-rdp.sh args>]

Run the test suite for setup-fedora-kde-rdp.sh.
Tests whose host prerequisites are missing (Incus daemon, NVIDIA GPU, host
Vulkan, VA-API, FreeRDP 3 dev headers, etc.) are automatically skipped with
an explicit reason.

Suite selection:
  --unit-only          Run only fast unit tests (no Incus)
  --ansible            Check syntax and lint playbooks without Incus
  --default, --minimal, --adoption, --drift, --fleet, --vulkan
                       Run one disposable Molecule scenario
  --integration-only   Run only the standalone Incus integration tests
  --container <name>   Run integration tests against an existing container
  --user <username>    Username inside existing container (default: kdeuser)
  --password <pass>    User password for --with-rdp-visual on an existing container
  --keep-container     Keep the ephemeral integration test container after run
  --rpm-cache          Cache downloaded Fedora RPMs in <repo>/.rpm-cache during provisioning
  --rpm-cache-dir <d>  Enable --rpm-cache using a custom host cache directory

Slow / heavy tests (opt-in; skipped by default):
  --with-reboot        Enable container restart boot-persistence test
  --with-rdp-visual    Enable headless FreeRDP 3 4-quadrant visual & resize test
  --with-docker-run    Enable 'docker run --rm hello-world' network pull test
  --all                Run all scenarios (with custom integration options, enable slow probes only)

Integration group opt-outs (speed up targeted runs):
  --skip-krdp          Skip Plasma Wayland & KRdp service checks
  --skip-ssh           Skip hardened sshd & live SSH client checks
  --skip-proxies       Skip Incus host proxy device checks
  --skip-dev-tools     Skip dev tools, uv, conda/mamba checks
  --skip-vscode        Skip VS Code checks
  --skip-docker        Skip isolated Docker checks
  --skip-gpu           Skip Vulkan, VA-API & NVIDIA/CUDA checks
  --skip-limits        Skip CPU/memory/storage limits & egress-only ACL checks

  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --ansible)
      exec "$SCRIPT_DIR/ansible-check.sh"
      ;;
    --default | --minimal | --adoption | --drift | --fleet | --vulkan)
      SCENARIO="${1#--}"
      shift
      ;;
    --unit-only)
      RUN_INTEGRATION=false
      shift
      ;;
    --integration-only)
      RUN_UNIT=false
      shift
      ;;
    --rpm-cache-dir)
      CACHE="$(realpath -m "$2")"
      INTEGRATION_ARGS+=("$1" "$2")
      shift 2
      ;;
    --rpm-cache)
      CACHE="$SCRIPT_DIR/../.rpm-cache"
      INTEGRATION_ARGS+=("$1")
      shift
      ;;
    --all)
      FULL=true
      INTEGRATION_ARGS+=("$1")
      shift
      ;;
    --container | --user | --password)
      CUSTOM=true
      INTEGRATION_ARGS+=("$1" "$2")
      shift 2
      ;;
    --keep-container | --with-reboot | --with-rdp-visual | --with-docker-run | \
      --skip-krdp | --skip-ssh | --skip-proxies | --skip-dev-tools | --skip-vscode | --skip-docker | --skip-gpu | --skip-limits)
      CUSTOM=true
      INTEGRATION_ARGS+=("$1")
      shift
      ;;
    --)
      CUSTOM=true
      INTEGRATION_ARGS+=("$@")
      break
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s (use --help)\n' "$1" >&2
      exit 2
      ;;
  esac
done

if [[ -n "$CACHE" ]]; then export KDE_TEST_RPM_CACHE="$CACHE"; fi
if [[ -n "$SCENARIO" ]]; then
  if [[ "$CUSTOM" == true ]]; then
    echo "Molecule scenarios only accept cache options" >&2
    exit 2
  fi
  cd "$SCRIPT_DIR/.." || exit 1
  exec molecule test -s "$SCENARIO"
fi

RC=0
if [[ "$RUN_UNIT" == true ]]; then
  "${SCRIPT_DIR}/test-unit.sh" || RC=1
  python3 -B "${SCRIPT_DIR}/test_manage.py" || RC=1
fi

if [[ "$FULL" == true && "$RUN_UNIT" == true && "$RUN_INTEGRATION" == true && "$CUSTOM" == false ]]; then
  cd "$SCRIPT_DIR/.." || exit 1
  ./tests/ansible-check.sh || RC=1
  molecule test -s default || RC=1
  seed="$(mktemp -d)" || exit 1
  # shellcheck disable=SC2317 # Invoked via EXIT trap.
  cleanup_seed() {
    python3 molecule/shared/fixture.py cleanup "$seed" && rmdir "$seed" || exit 1
  }
  trap cleanup_seed EXIT
  python3 molecule/shared/fixture.py seed "$seed" || exit 1
  export KDE_TEST_SEED="$seed/primary"
  for scenario in minimal adoption drift fleet vulkan; do
    molecule test -s "$scenario" || RC=1
  done
elif [[ "$RUN_INTEGRATION" == true ]]; then
  "${SCRIPT_DIR}/test-integration.sh" "${INTEGRATION_ARGS[@]}" || RC=1
fi

exit "$RC"
