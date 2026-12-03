#!/usr/bin/env bash
# Shared lightweight test helpers for setup-fedora-kde-rdp.sh test suite.

PASS_COUNT=0
FAIL_COUNT=0
SKIP_COUNT=0
FAILED_TESTS=()
SKIPPED_TESTS=()

_test_color() {
  local code="$1"
  shift
  if [[ -t 1 ]]; then
    printf '\033[%sm%s\033[0m' "$code" "$*"
  else
    printf '%s' "$*"
  fi
}

pass() {
  local name="$1"
  PASS_COUNT=$((PASS_COUNT + 1))
  printf '  [%s] %s\n' "$(_test_color '1;32' 'PASS')" "$name"
}

fail() {
  local name="$1"
  local detail="${2:-}"
  FAIL_COUNT=$((FAIL_COUNT + 1))
  if [[ -n "$detail" ]]; then
    FAILED_TESTS+=("${name}: ${detail}")
    printf '  [%s] %s — %s\n' "$(_test_color '1;31' 'FAIL')" "$name" "$detail"
  else
    FAILED_TESTS+=("${name}")
    printf '  [%s] %s\n' "$(_test_color '1;31' 'FAIL')" "$name"
  fi
}

skip() {
  local name="$1"
  local reason="$2"
  SKIP_COUNT=$((SKIP_COUNT + 1))
  SKIPPED_TESTS+=("${name}: ${reason}")
  printf '  [%s] %s — %s\n' "$(_test_color '1;33' 'SKIP')" "$name" "$reason"
}

section() {
  printf '\n%s\n' "$(_test_color '1;34' "==> $*")"
}

assert_eq() {
  local name="$1" expected="$2" actual="$3"
  if [[ "$expected" == "$actual" ]]; then
    pass "$name"
  else
    fail "$name" "expected '${expected}', got '${actual}'"
  fi
}

assert_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    pass "$name"
  else
    fail "$name" "expected output to contain '${needle}'"
  fi
}

assert_not_contains() {
  local name="$1" haystack="$2" needle="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    pass "$name"
  else
    fail "$name" "expected output NOT to contain '${needle}'"
  fi
}

assert_succeeds() {
  local name="$1"
  shift
  local out
  if out="$("$@" 2>&1)"; then
    pass "$name"
  else
    fail "$name" "command failed: ${out}"
  fi
}

assert_fails() {
  local name="$1"
  shift
  if "$@" >/dev/null 2>&1; then
    fail "$name" "expected failure, but succeeded"
  else
    pass "$name"
  fi
}

print_summary() {
  local label="${1:-Test Suite}"
  printf '\n====================================================================\n'
  printf '%s Summary: %s passed, %s failed, %s skipped\n' \
    "$label" \
    "$(_test_color '1;32' "$PASS_COUNT")" \
    "$(_test_color '1;31' "$FAIL_COUNT")" \
    "$(_test_color '1;33' "$SKIP_COUNT")"

  if [[ ${#SKIPPED_TESTS[@]} -gt 0 ]]; then
    printf '\nSkipped tests:\n'
    local item
    for item in "${SKIPPED_TESTS[@]}"; do
      printf '  - %s\n' "$item"
    done
  fi

  if [[ ${#FAILED_TESTS[@]} -gt 0 ]]; then
    printf '\nFailed tests:\n'
    local item
    for item in "${FAILED_TESTS[@]}"; do
      printf '  - %s\n' "$item"
    done
  fi
  printf '====================================================================\n'

  (( FAIL_COUNT == 0 ))
}
