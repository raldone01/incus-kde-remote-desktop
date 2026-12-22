#!/usr/bin/env bash
# Keep the original creation flags and expose named Ansible operations.
SETUP_SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  set -euo pipefail
  case "${1:-}" in
    --inspect | --adopt | --update | --update-all)
      exec python3 "$SETUP_SCRIPT_DIR/ansible/manage.py" "$@"
      ;;
  esac
fi

# shellcheck source=lib/incus.sh
source "$SETUP_SCRIPT_DIR/lib/incus.sh"
# shellcheck source=lib/installers.sh
source "$SETUP_SCRIPT_DIR/lib/installers.sh"
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
