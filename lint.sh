#!/usr/bin/env bash
set -euo pipefail

# Lint and format all shell scripts in this repository using bash -n,
# ShellCheck, and shfmt.

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODE="check"

# Consistent shfmt formatting options matching the repository style:
#   -i 2  : 2-space indentation
#   -ci   : indent switch/case bodies
SHFMT_ARGS=(-i 2 -ci)

usage() {
  cat <<EOF
Usage: $(basename "$0") [--check | --format | --help]

Check or format all shell scripts in this repository using:
  - bash -n      (syntax check)
  - shellcheck   (static analysis / linting)
  - shfmt        (consistent 2-space shell formatting)

Options:
  --check        Check syntax, lint, and formatting without modifying files (default)
  --format, -f   Format all scripts in-place with shfmt, then run bash -n and shellcheck
  -h, --help     Show this help message

Install tools on Fedora:
  sudo dnf install ShellCheck shfmt
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --check)
      MODE="check"
      shift
      ;;
    --format | -f | --fix)
      MODE="format"
      shift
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

# Collect all .sh scripts in the repo (excluding .git and .rpm-cache)
mapfile -t SHELL_SCRIPTS < <(
  find "$REPO_ROOT" \
    -path "${REPO_ROOT}/.git" -prune -o \
    -path "${REPO_ROOT}/.venv" -prune -o \
    -path "${REPO_ROOT}/.ansible" -prune -o \
    -path "${REPO_ROOT}/.rpm-cache" -prune -o \
    -type f -name '*.sh' -print |
    sort
)

if [[ ${#SHELL_SCRIPTS[@]} -eq 0 ]]; then
  printf 'No shell scripts found.\n'
  exit 0
fi

RC=0

printf '==> bash -n (%d script(s))\n' "${#SHELL_SCRIPTS[@]}"
for script in "${SHELL_SCRIPTS[@]}"; do
  if ! bash -n "$script"; then
    RC=1
  fi
done

if command -v shfmt >/dev/null 2>&1; then
  if [[ "$MODE" == "format" ]]; then
    printf '\n==> shfmt -w %s\n' "${SHFMT_ARGS[*]}"
    shfmt -w "${SHFMT_ARGS[@]}" "${SHELL_SCRIPTS[@]}"
  else
    printf '\n==> shfmt -d %s\n' "${SHFMT_ARGS[*]}"
    if ! shfmt -d "${SHFMT_ARGS[@]}" "${SHELL_SCRIPTS[@]}"; then
      printf 'Formatting differences found. Run ./lint.sh --format to fix.\n' >&2
      RC=1
    fi
  fi
else
  printf '\n[warn] shfmt not found (install with: sudo dnf install shfmt)\n' >&2
  RC=1
fi

if command -v shellcheck >/dev/null 2>&1; then
  printf '\n==> shellcheck -x\n'
  if ! shellcheck -x -P "$REPO_ROOT" "${SHELL_SCRIPTS[@]}"; then
    RC=1
  fi
else
  printf '\n[warn] shellcheck not found (install with: sudo dnf install ShellCheck)\n' >&2
  RC=1
fi

if ((RC == 0)); then
  printf '\nAll shell checks passed (%d script(s)).\n' "${#SHELL_SCRIPTS[@]}"
fi

exit "$RC"
