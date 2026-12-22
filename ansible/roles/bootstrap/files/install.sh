#!/usr/bin/env bash
set -euo pipefail
# shellcheck source=setup-fedora-kde-rdp.sh
source "$(dirname "$0")/../../../../setup-fedora-kde-rdp.sh"
case "$1" in
  system) install_extras ;;
  user)
    install_antigravity_cli "$CONTAINER_NAME" "$USERNAME"
    install_nvm "$CONTAINER_NAME" "$USERNAME"
    ;;
esac
