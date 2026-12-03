#!/usr/bin/env bash
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

RUN_UNIT=true
RUN_INTEGRATION=true
INTEGRATION_ARGS=()

usage() {
  cat <<EOF
Usage: $(basename "$0") [options] [-- <extra setup-fedora-kde-rdp.sh args>]

Run the test suite for setup-fedora-kde-rdp.sh.
Tests whose host prerequisites are missing (Incus daemon, NVIDIA GPU, host
Vulkan, VA-API, etc.) are automatically skipped with a clear reason.

Options:
  --unit-only          Run only fast unit & static regression tests (no Incus)
  --integration-only   Run only Incus container integration tests
  --container <name>   Run integration tests against an existing container
  --user <username>    Username inside existing container (default: kdeuser)
  --keep-container     Keep the ephemeral integration test container after run
  -h, --help           Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --unit-only)
      RUN_INTEGRATION=false
      shift
      ;;
    --integration-only)
      RUN_UNIT=false
      shift
      ;;
    --container|--user)
      INTEGRATION_ARGS+=("$1" "$2")
      shift 2
      ;;
    --keep-container)
      INTEGRATION_ARGS+=("$1")
      shift
      ;;
    --)
      INTEGRATION_ARGS+=("$@")
      break
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      printf 'Unknown option: %s (use --help)\n' "$1" >&2
      exit 2
      ;;
  esac
done

RC=0
if [[ "$RUN_UNIT" == true ]]; then
  "${SCRIPT_DIR}/test-unit.sh" || RC=1
fi

if [[ "$RUN_INTEGRATION" == true ]]; then
  "${SCRIPT_DIR}/test-integration.sh" "${INTEGRATION_ARGS[@]}" || RC=1
fi

exit "$RC"
