#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."
export ANSIBLE_INVENTORY="$PWD/tests/inventory.yml"
for play in ansible/{adopt,create,site}.yml molecule/shared/*.yml; do
  ansible-playbook --syntax-check "$play"
done
ansible-lint --offline ansible molecule/shared
