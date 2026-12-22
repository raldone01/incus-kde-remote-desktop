#!/usr/bin/env bash
# run_sourced intentionally passes single-quoted bash snippets to be evaluated in a subshell.
# shellcheck disable=SC2016
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
SETUP_SCRIPT="${REPO_ROOT}/setup-fedora-kde-rdp.sh"

# shellcheck source=tests/lib.sh
source "${SCRIPT_DIR}/lib.sh"

# Helper that runs a snippet in a clean subshell with setup-fedora-kde-rdp.sh sourced
run_sourced() {
  local code="$1"
  bash -c "set -euo pipefail; source '${SETUP_SCRIPT}'; ${code}"
}

section "Antigravity maintenance"

assert_succeeds "update targets only the requested app and user CLI" run_sourced '
  incus() { [[ "$*" == "exec desk -- test -x /opt/antigravity/antigravity" || "$*" == "exec desk -- id -u alice" ]]; }
  install_antigravity_app() { [[ "$INSTALL_ANTIGRAVITY" == true && "$*" == desk ]]; updated=true; }
  install_antigravity_cli() { [[ "$updated" == true && "$*" == "desk alice" ]]; }
  parse_args() { exit 1; }
  main --update-antigravity desk alice
'
assert_fails "update stops if Antigravity is absent" run_sourced '
  incus() { return 1; }
  install_antigravity_app() { exit 0; }
  main --update-antigravity desk
'

section "Syntax & Sourceability"

assert_succeeds "setup-fedora-kde-rdp.sh has valid bash syntax" bash -n "$SETUP_SCRIPT"

# Verify sourcing does not execute main(), does not exit, and preserves caller options
assert_succeeds "sourcing script does not run main or enable errexit on caller" \
  bash -c "set +e; source '${SETUP_SCRIPT}'; [[ \$- != *e* ]] && declare -F main >/dev/null && declare -F parse_args >/dev/null && declare -F validate_inputs >/dev/null"

HELP_OUT="$("$SETUP_SCRIPT" --help 2>&1 || true)"
assert_contains "--help documents --authorized-key" "$HELP_OUT" "--authorized-key"
assert_contains "--help documents --proxy-rdp-host-port" "$HELP_OUT" "--proxy-rdp-host-port"
assert_contains "--help documents --proxy-ssh-host-port" "$HELP_OUT" "--proxy-ssh-host-port"
assert_contains "--help documents --no-dev-tools" "$HELP_OUT" "--no-dev-tools"
assert_contains "--help documents --no-vscode" "$HELP_OUT" "--no-vscode"
assert_contains "--help documents --antigravity" "$HELP_OUT" "--antigravity"
assert_contains "--help documents --no-antigravity" "$HELP_OUT" "--no-antigravity"
assert_contains "--help documents --browsers" "$HELP_OUT" "--browsers"
assert_contains "--help documents --no-browsers" "$HELP_OUT" "--no-browsers"
assert_contains "--help documents --nonfree-ffmpeg" "$HELP_OUT" "--nonfree-ffmpeg"
assert_contains "--help documents --no-nonfree-ffmpeg" "$HELP_OUT" "--no-nonfree-ffmpeg"
assert_contains "--help documents --cuda" "$HELP_OUT" "--cuda"
assert_contains "--help documents --no-workaround-incus-4543" "$HELP_OUT" "--no-workaround-incus-4543"
assert_contains "--help documents --workaround-kpipewire-vulkan" "$HELP_OUT" "--workaround-kpipewire-vulkan"
assert_contains "--help documents --kpipewire-vulkan-repo" "$HELP_OUT" "--kpipewire-vulkan-repo"
assert_contains "--help documents --kpipewire-vulkan-branch" "$HELP_OUT" "--kpipewire-vulkan-branch"
assert_contains "--help documents --kpipewire-vulkan-path" "$HELP_OUT" "--kpipewire-vulkan-path"
assert_contains "--help documents --print-command" "$HELP_OUT" "--print-command"
assert_contains "--help documents --cpu" "$HELP_OUT" "--cpu"
assert_contains "--help documents --memory" "$HELP_OUT" "--memory"
assert_contains "--help documents --memlock" "$HELP_OUT" "--memlock"
assert_contains "--help documents --storage" "$HELP_OUT" "--storage"
assert_contains "--help documents --egress-only" "$HELP_OUT" "--egress-only"
assert_contains "--help documents --rpm-cache" "$HELP_OUT" "--rpm-cache"
assert_contains "--help documents --rpm-cache-dir" "$HELP_OUT" "--rpm-cache-dir"
assert_contains "--help documents --host-timezone" "$HELP_OUT" "--host-timezone"
assert_contains "--help documents --no-host-timezone" "$HELP_OUT" "--no-host-timezone"

section "PCI Address Normalization"

assert_eq "normalize_pci_addr short BDF" "0000:01:00.0" \
  "$(run_sourced 'normalize_pci_addr 01:00.0')"
assert_eq "normalize_pci_addr full BDF" "0000:01:00.0" \
  "$(run_sourced 'normalize_pci_addr 0000:01:00.0')"
assert_eq "normalize_pci_addr 8-digit nvidia-smi BDF" "0000:01:00.0" \
  "$(run_sourced 'normalize_pci_addr 00000000:01:00.0')"
assert_eq "normalize_pci_addr uppercase normalized to lowercase" "0000:ab:cd.1" \
  "$(run_sourced 'normalize_pci_addr 0000:AB:CD.1')"
assert_fails "normalize_pci_addr rejects garbage" \
  run_sourced 'normalize_pci_addr not-a-pci-addr'

section "CLI Argument Parsing & Defaults"

assert_eq "default flags match expectations" \
  "fedora-kde-rdp|kdeuser|hd|1|||0.0.0.0|true|auto|true|true|false|false|false|all|auto|auto|auto|true" \
  "$(run_sourced 'parse_args; printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s" "$CONTAINER_NAME" "$USERNAME" "$RESOLUTION" "$SCALE" "$PROXY_RDP_HOST_PORT" "$PROXY_SSH_HOST_PORT" "$LISTEN_ADDRESS" "$INSTALL_DOCKER" "$INSTALL_CUDA" "$INSTALL_DEV_TOOLS" "$INSTALL_VSCODE" "$INSTALL_ANTIGRAVITY" "$INSTALL_BROWSERS" "$INSTALL_NONFREE_FFMPEG" "${GPU_SPECS[*]}" "$VAAPI_SPEC" "$WORKAROUND_INCUS_4543" "$WORKAROUND_KPIPEWIRE_VULKAN" "$HOST_TIMEZONE"')"

assert_eq "opt-out and opt-in flags toggle optional components" \
  "false|false|false|false|true|true|true|none|none|false|true|false" \
  "$(run_sourced 'parse_args --no-docker --no-cuda --no-dev-tools --no-vscode --antigravity --browsers --nonfree-ffmpeg --no-gpu --no-vaapi --no-workaround-incus-4543 --workaround-kpipewire-vulkan --no-host-timezone; printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s" "$INSTALL_DOCKER" "$INSTALL_CUDA" "$INSTALL_DEV_TOOLS" "$INSTALL_VSCODE" "$INSTALL_ANTIGRAVITY" "$INSTALL_BROWSERS" "$INSTALL_NONFREE_FFMPEG" "${GPU_SPECS[*]}" "$VAAPI_SPEC" "$WORKAROUND_INCUS_4543" "$WORKAROUND_KPIPEWIRE_VULKAN" "$HOST_TIMEZONE"')"

assert_eq "positive and negative toggle pairs override earlier flags (last wins)" \
  "true|true|true|true|false|false|false|false|false|false|false|true" \
  "$(run_sourced 'parse_args --no-docker --docker --no-cuda --cuda --no-dev-tools --dev-tools --no-vscode --vscode --antigravity --no-antigravity --browsers --no-browsers --nonfree-ffmpeg --no-nonfree-ffmpeg --egress-only --no-egress-only --workaround-kpipewire-vulkan --no-workaround-kpipewire-vulkan --rpm-cache --no-rpm-cache --recreate --no-recreate --no-host-timezone --host-timezone; printf "%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s" "$INSTALL_DOCKER" "$INSTALL_CUDA" "$INSTALL_DEV_TOOLS" "$INSTALL_VSCODE" "$INSTALL_ANTIGRAVITY" "$INSTALL_BROWSERS" "$INSTALL_NONFREE_FFMPEG" "$EGRESS_ONLY" "$WORKAROUND_KPIPEWIRE_VULKAN" "$RPM_CACHE" "$RECREATE" "$HOST_TIMEZONE"')"

assert_eq "INSTALL_CUDA auto resolves to false when no NVIDIA GPU is passed through" \
  "false" \
  "$(run_sourced 'parse_args --no-gpu; NVIDIA_ENABLED=false; resolve_effective_options; printf "%s" "$INSTALL_CUDA"')"

assert_eq "INSTALL_CUDA auto resolves to true when an NVIDIA GPU is passed through" \
  "true" \
  "$(run_sourced 'parse_args; NVIDIA_ENABLED=true; resolve_effective_options; printf "%s" "$INSTALL_CUDA"')"

assert_eq "--no-cuda overrides NVIDIA auto-enable" \
  "false" \
  "$(run_sourced 'parse_args --no-cuda; NVIDIA_ENABLED=true; resolve_effective_options; printf "%s" "$INSTALL_CUDA"')"

assert_eq "--cuda forces enable without NVIDIA GPU" \
  "true" \
  "$(run_sourced 'parse_args --no-gpu --cuda; NVIDIA_ENABLED=false; resolve_effective_options; printf "%s" "$INSTALL_CUDA"')"

PRINTED_CMD="$("$SETUP_SCRIPT" --print-command --no-gpu -n pinned-box -u alice --antigravity --browsers --nonfree-ffmpeg)"
assert_contains "--print-command outputs explicit --name" "$PRINTED_CMD" "--name pinned-box"
assert_contains "--print-command outputs explicit --no-cuda when no NVIDIA GPU" "$PRINTED_CMD" "--no-cuda"
assert_contains "--print-command outputs explicit --docker" "$PRINTED_CMD" "--docker"
assert_contains "--print-command outputs explicit --antigravity" "$PRINTED_CMD" "--antigravity"
assert_contains "--print-command outputs explicit --browsers" "$PRINTED_CMD" "--browsers"
assert_contains "--print-command outputs explicit --nonfree-ffmpeg" "$PRINTED_CMD" "--nonfree-ffmpeg"
assert_contains "--print-command outputs explicit --no-egress-only" "$PRINTED_CMD" "--no-egress-only"
assert_contains "--print-command outputs explicit --host-timezone by default" "$PRINTED_CMD" "--host-timezone"
assert_contains "--print-command outputs explicit --no-rpm-cache" "$PRINTED_CMD" "--no-rpm-cache"
assert_contains "--print-command outputs explicit --no-recreate" "$PRINTED_CMD" "--no-recreate"
assert_eq "--print-command round-trips cleanly back into parse_args" \
  "pinned-box|alice|none|true|false|true|true|true|true|true|false|false|true|false|false" \
  "$(run_sourced "eval \"set -- ${PRINTED_CMD}\"; shift; parse_args \"\$@\"; printf '%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s|%s' \"\$CONTAINER_NAME\" \"\$USERNAME\" \"\${GPU_SPECS[*]}\" \"\$INSTALL_DOCKER\" \"\$INSTALL_CUDA\" \"\$INSTALL_DEV_TOOLS\" \"\$INSTALL_VSCODE\" \"\$INSTALL_ANTIGRAVITY\" \"\$INSTALL_BROWSERS\" \"\$INSTALL_NONFREE_FFMPEG\" \"\$EGRESS_ONLY\" \"\$WORKAROUND_KPIPEWIRE_VULKAN\" \"\$HOST_TIMEZONE\" \"\$RPM_CACHE\" \"\$RECREATE\"")"

PRINTED_NO_TZ_CMD="$("$SETUP_SCRIPT" --print-command --no-gpu --no-host-timezone)"
assert_contains "--print-command outputs explicit --no-host-timezone when opted out" "$PRINTED_NO_TZ_CMD" "--no-host-timezone"
assert_eq "--print-command --no-host-timezone round-trips to HOST_TIMEZONE=false" \
  "false" \
  "$(run_sourced "eval \"set -- ${PRINTED_NO_TZ_CMD}\"; shift; parse_args \"\$@\"; printf '%s' \"\$HOST_TIMEZONE\"")"

assert_eq "default kpipewire-vulkan repo and branch match expectations (auto mode)" \
  "auto|https://github.com/raldone01/kpipewire.git|vulkan-video-encoding-upstream|" \
  "$(run_sourced 'parse_args; printf "%s|%s|%s|%s" "$WORKAROUND_KPIPEWIRE_VULKAN" "$KPIPEWIRE_VULKAN_REPO" "$KPIPEWIRE_VULKAN_BRANCH" "$KPIPEWIRE_VULKAN_PATH"')"

assert_eq "WORKAROUND_KPIPEWIRE_VULKAN auto resolves to false when no GPU/Vulkan is passed through" \
  "false" \
  "$(run_sourced 'parse_args --no-gpu; resolve_gpu_specs; resolve_effective_options; printf "%s" "$WORKAROUND_KPIPEWIRE_VULKAN"')"

assert_eq "WORKAROUND_KPIPEWIRE_VULKAN auto resolves to true when a Vulkan GPU is passed through" \
  "true" \
  "$(run_sourced 'parse_args; RESOLVED_GPU_DEVICES=("gputype=physical mode=0666"); NVIDIA_ENABLED=true; resolve_effective_options; printf "%s" "$WORKAROUND_KPIPEWIRE_VULKAN"')"

assert_eq "--no-workaround-kpipewire-vulkan overrides Vulkan passthrough auto-enable" \
  "false" \
  "$(run_sourced 'parse_args --no-workaround-kpipewire-vulkan; RESOLVED_GPU_DEVICES=("gputype=physical mode=0666"); NVIDIA_ENABLED=true; resolve_effective_options; printf "%s" "$WORKAROUND_KPIPEWIRE_VULKAN"')"

assert_eq "--workaround-kpipewire-vulkan forces enable without GPU passthrough" \
  "true" \
  "$(run_sourced 'parse_args --no-gpu --workaround-kpipewire-vulkan; resolve_gpu_specs; resolve_effective_options; printf "%s" "$WORKAROUND_KPIPEWIRE_VULKAN"')"

assert_fails "resolve_effective_options rejects invalid WORKAROUND_KPIPEWIRE_VULKAN" \
  run_sourced 'WORKAROUND_KPIPEWIRE_VULKAN=bogus; resolve_effective_options'

assert_eq "resolve_kpipewire_vulkan_source defaults to raldone01/kpipewire vulkan-video-encoding-upstream" \
  "git|https://github.com/raldone01/kpipewire.git|vulkan-video-encoding-upstream|" \
  "$(run_sourced 'parse_args --workaround-kpipewire-vulkan; resolve_kpipewire_vulkan_source; printf "%s|%s|%s|%s" "$RESOLVED_KPIPEWIRE_SOURCE_MODE" "$RESOLVED_KPIPEWIRE_GIT_REPO" "$RESOLVED_KPIPEWIRE_GIT_BRANCH" "$RESOLVED_KPIPEWIRE_GIT_SUBDIR"')"

assert_eq "resolve_kpipewire_vulkan_source supports custom git repo, branch, and subdir path" \
  "true|git|https://invent.kde.org/plasma/kpipewire.git|master|sub/kpipewire" \
  "$(run_sourced 'parse_args --kpipewire-vulkan-repo https://invent.kde.org/plasma/kpipewire.git --kpipewire-vulkan-branch master --kpipewire-vulkan-path sub/kpipewire/; resolve_kpipewire_vulkan_source; printf "%s|%s|%s|%s|%s" "$WORKAROUND_KPIPEWIRE_VULKAN" "$RESOLVED_KPIPEWIRE_SOURCE_MODE" "$RESOLVED_KPIPEWIRE_GIT_REPO" "$RESOLVED_KPIPEWIRE_GIT_BRANCH" "$RESOLVED_KPIPEWIRE_GIT_SUBDIR"')"

TMP_KPW_DIR="$(mktemp -d)"
mkdir -p "${TMP_KPW_DIR}/nested/kpipewire"
touch "${TMP_KPW_DIR}/CMakeLists.txt" "${TMP_KPW_DIR}/nested/kpipewire/CMakeLists.txt"

assert_eq "resolve_kpipewire_vulkan_source supports local host path via --kpipewire-vulkan-path" \
  "true|local|${TMP_KPW_DIR}" \
  "$(run_sourced "parse_args --kpipewire-vulkan-path '${TMP_KPW_DIR}'; resolve_kpipewire_vulkan_source; printf '%s|%s|%s' \"\$WORKAROUND_KPIPEWIRE_VULKAN\" \"\$RESOLVED_KPIPEWIRE_SOURCE_MODE\" \"\$RESOLVED_KPIPEWIRE_LOCAL_DIR\"")"

assert_eq "resolve_kpipewire_vulkan_source supports local host path via --kpipewire-vulkan-repo" \
  "true|local|${TMP_KPW_DIR}" \
  "$(run_sourced "parse_args --kpipewire-vulkan-repo '${TMP_KPW_DIR}'; resolve_kpipewire_vulkan_source; printf '%s|%s|%s' \"\$WORKAROUND_KPIPEWIRE_VULKAN\" \"\$RESOLVED_KPIPEWIRE_SOURCE_MODE\" \"\$RESOLVED_KPIPEWIRE_LOCAL_DIR\"")"

assert_eq "resolve_kpipewire_vulkan_source supports local repo + relative subdir path" \
  "true|local|${TMP_KPW_DIR}/nested/kpipewire" \
  "$(run_sourced "parse_args --kpipewire-vulkan-repo '${TMP_KPW_DIR}' --kpipewire-vulkan-path nested/kpipewire; resolve_kpipewire_vulkan_source; printf '%s|%s|%s' \"\$WORKAROUND_KPIPEWIRE_VULKAN\" \"\$RESOLVED_KPIPEWIRE_SOURCE_MODE\" \"\$RESOLVED_KPIPEWIRE_LOCAL_DIR\"")"

assert_eq "resolve_kpipewire_vulkan_source expands leading tilde in --kpipewire-vulkan-path" \
  "local|${TMP_KPW_DIR}/nested/kpipewire" \
  "$(HOME="$TMP_KPW_DIR" run_sourced 'parse_args --kpipewire-vulkan-path "~/nested/kpipewire"; resolve_kpipewire_vulkan_source; printf "%s|%s" "$RESOLVED_KPIPEWIRE_SOURCE_MODE" "$RESOLVED_KPIPEWIRE_LOCAL_DIR"')"

assert_fails "resolve_kpipewire_vulkan_source rejects missing local directory" \
  run_sourced 'parse_args --kpipewire-vulkan-path /nonexistent/kpipewire-dir; resolve_kpipewire_vulkan_source'

assert_fails "resolve_kpipewire_vulkan_source rejects local directory without CMakeLists.txt" \
  run_sourced "parse_args --kpipewire-vulkan-path '${TMP_KPW_DIR}/nested'; resolve_kpipewire_vulkan_source"

assert_fails "resolve_kpipewire_vulkan_source rejects parent traversal in repo subdir path" \
  run_sourced 'parse_args --kpipewire-vulkan-repo https://example.com/repo.git --kpipewire-vulkan-path ../escape; resolve_kpipewire_vulkan_source'

assert_fails "resolve_kpipewire_vulkan_source rejects two conflicting local paths" \
  run_sourced "parse_args --kpipewire-vulkan-repo '${TMP_KPW_DIR}' --kpipewire-vulkan-path '${TMP_KPW_DIR}'; resolve_kpipewire_vulkan_source"

PRINTED_KPW_GIT="$("$SETUP_SCRIPT" --print-command --no-gpu --kpipewire-vulkan-repo https://example.com/kpw.git --kpipewire-vulkan-branch my-branch --kpipewire-vulkan-path src-sub)"
assert_contains "--print-command outputs --workaround-kpipewire-vulkan" "$PRINTED_KPW_GIT" "--workaround-kpipewire-vulkan"
assert_contains "--print-command outputs --kpipewire-vulkan-repo" "$PRINTED_KPW_GIT" "--kpipewire-vulkan-repo https://example.com/kpw.git"
assert_contains "--print-command outputs --kpipewire-vulkan-branch" "$PRINTED_KPW_GIT" "--kpipewire-vulkan-branch my-branch"
assert_contains "--print-command outputs --kpipewire-vulkan-path" "$PRINTED_KPW_GIT" "--kpipewire-vulkan-path src-sub"

PRINTED_KPW_LOCAL="$("$SETUP_SCRIPT" --print-command --no-gpu --kpipewire-vulkan-path "${TMP_KPW_DIR}")"
assert_contains "--print-command outputs local --kpipewire-vulkan-path" "$PRINTED_KPW_LOCAL" "--kpipewire-vulkan-path ${TMP_KPW_DIR}"

rm -rf "$TMP_KPW_DIR"

assert_eq "--workaround-incus-4543 force-enables workaround" \
  "true" \
  "$(run_sourced 'parse_args --workaround-incus-4543; printf "%s" "$WORKAROUND_INCUS_4543"')"

assert_succeeds "incus_version_affected_by_4543 matches 7.7" \
  run_sourced 'incus_version_affected_by_4543 7.7'
assert_succeeds "incus_version_affected_by_4543 matches 7.7.0" \
  run_sourced 'incus_version_affected_by_4543 7.7.0'
assert_succeeds "incus_version_affected_by_4543 matches 7.7.1" \
  run_sourced 'incus_version_affected_by_4543 7.7.1'
assert_succeeds "incus_version_affected_by_4543 matches 7.7.2" \
  run_sourced 'incus_version_affected_by_4543 7.7.2'
assert_succeeds "incus_version_affected_by_4543 matches 7.7.10" \
  run_sourced 'incus_version_affected_by_4543 7.7.10'
assert_succeeds "incus_version_affected_by_4543 matches 7.7.1-rc1" \
  run_sourced 'incus_version_affected_by_4543 7.7.1-rc1'
assert_fails "incus_version_affected_by_4543 rejects 7.8" \
  run_sourced 'incus_version_affected_by_4543 7.8'
assert_fails "incus_version_affected_by_4543 rejects 7.8.0" \
  run_sourced 'incus_version_affected_by_4543 7.8.0'
assert_fails "incus_version_affected_by_4543 rejects 7.6.9" \
  run_sourced 'incus_version_affected_by_4543 7.6.9'
assert_fails "incus_version_affected_by_4543 rejects 6.22.0" \
  run_sourced 'incus_version_affected_by_4543 6.22.0'
assert_fails "incus_version_affected_by_4543 rejects garbage" \
  run_sourced 'incus_version_affected_by_4543 not-a-version'

assert_eq "custom name, user, proxy ports, and repeatable flags" \
  "devbox|alice|3389|2222|127.0.0.1|2|id:0 id:1" \
  "$(run_sourced 'parse_args -n devbox -u alice --proxy-rdp-host-port 3389 --proxy-ssh-host-port 2222 -l 127.0.0.1 -k k1 -k k2 --gpu id:0,id:1; printf "%s|%s|%s|%s|%s|%s|%s" "$CONTAINER_NAME" "$USERNAME" "$PROXY_RDP_HOST_PORT" "$PROXY_SSH_HOST_PORT" "$LISTEN_ADDRESS" "${#AUTHORIZED_KEY_INPUTS[@]}" "${GPU_SPECS[*]}"')"

assert_eq "resource limits and egress-only flags parse cleanly" \
  "4|8GiB|214748364800|40GiB|true" \
  "$(run_sourced 'parse_args --cpu 4 --memory 8GiB --memlock 214748364800 --storage 40GiB --egress-only; printf "%s|%s|%s|%s|%s" "$CPU_LIMIT" "$MEMORY_LIMIT" "$MEMLOCK_LIMIT" "$STORAGE_LIMIT" "$EGRESS_ONLY"')"

PRINTED_MEMLOCK_CMD="$("$SETUP_SCRIPT" --print-command --no-gpu --memlock 214748364800)"
assert_contains "--print-command outputs --memlock when specified" "$PRINTED_MEMLOCK_CMD" "--memlock 214748364800"
assert_eq "--print-command --memlock round-trips back into parse_args" \
  "214748364800" \
  "$(run_sourced "eval \"set -- ${PRINTED_MEMLOCK_CMD}\"; shift; parse_args \"\$@\"; validate_inputs; printf '%s' \"\$RESOLVED_MEMLOCK_LIMIT\"")"

assert_fails "parse_args rejects missing argument value for --memlock" \
  run_sourced 'parse_args --memlock'

assert_eq "rpm-cache defaults to disabled" \
  "false||" \
  "$(run_sourced 'parse_args; resolve_rpm_cache_dir; printf "%s|%s|%s" "$RPM_CACHE" "$RPM_CACHE_DIR" "$RESOLVED_RPM_CACHE_DIR"')"

assert_eq "--rpm-cache resolves default gitignored cache path per Fedora version" \
  "true|${REPO_ROOT}/.rpm-cache/fedora-45" \
  "$(run_sourced 'parse_args --rpm-cache; resolve_rpm_cache_dir; printf "%s|%s" "$RPM_CACHE" "$RESOLVED_RPM_CACHE_DIR"')"

assert_eq "--rpm-cache-dir enables cache and resolves custom path with Fedora version" \
  "true|/tmp/custom-rpm-cache/fedora-44" \
  "$(run_sourced 'parse_args --rpm-cache-dir /tmp/custom-rpm-cache/ --fedora-version 44; resolve_rpm_cache_dir; printf "%s|%s" "$RPM_CACHE" "$RESOLVED_RPM_CACHE_DIR"')"

assert_eq "--rpm-cache-dir expands literal leading tilde" \
  "${HOME}/my-rpm-cache/fedora-45" \
  "$(run_sourced 'parse_args --rpm-cache-dir "~/my-rpm-cache"; resolve_rpm_cache_dir; printf "%s" "$RESOLVED_RPM_CACHE_DIR"')"

assert_fails "parse_args rejects missing argument value for --rpm-cache-dir" \
  run_sourced 'parse_args --rpm-cache-dir'
assert_fails "resolve_rpm_cache_dir rejects root directory '/'" \
  run_sourced 'parse_args --rpm-cache-dir /; resolve_rpm_cache_dir'
assert_fails "resolve_rpm_cache_dir rejects non-directory file path" \
  run_sourced "parse_args --rpm-cache-dir '${SETUP_SCRIPT}'; resolve_rpm_cache_dir"

assert_fails "parse_args rejects unknown option" \
  run_sourced 'parse_args --definitely-unknown-flag'
assert_fails "parse_args rejects missing argument value" \
  run_sourced 'parse_args --proxy-ssh-host-port'

section "Input & Resolution Validation"

assert_eq "validate_inputs resolves hd preset" "1920x1080" \
  "$(run_sourced 'parse_args -r hd; validate_inputs; printf "%sx%s" "$WIDTH" "$HEIGHT"')"
assert_eq "validate_inputs resolves 4k preset" "3840x2160" \
  "$(run_sourced 'parse_args -r 4k; validate_inputs; printf "%sx%s" "$WIDTH" "$HEIGHT"')"
assert_eq "validate_inputs resolves custom WIDTHxHEIGHT" "2560x1440" \
  "$(run_sourced 'parse_args -r 2560x1440; validate_inputs; printf "%sx%s" "$WIDTH" "$HEIGHT"')"
assert_fails "validate_inputs rejects resolution below 640x480" \
  run_sourced 'parse_args -r 320x240; validate_inputs'
assert_fails "validate_inputs rejects invalid resolution string" \
  run_sourced 'parse_args -r ultrawide; validate_inputs'
assert_fails "validate_inputs rejects root username" \
  run_sourced 'parse_args -u root; validate_inputs'
assert_fails "validate_inputs rejects invalid username" \
  run_sourced 'parse_args -u InvalidUser; validate_inputs'
assert_fails "validate_inputs rejects invalid container name" \
  run_sourced 'parse_args -n -bad-name; validate_inputs'
assert_succeeds "validate_inputs accepts integer scales (1, 2, 3)" \
  run_sourced 'for s in 1 2 3; do parse_args -s "$s"; validate_inputs; done'
assert_succeeds "validate_inputs accepts fractional scales (0.5, 1.25, 1.5, 1.75, 2.5)" \
  run_sourced 'for s in 0.5 1.25 1.5 1.75 2.5; do parse_args -s "$s"; validate_inputs; done'
assert_fails "validate_inputs rejects non-numeric scale" \
  run_sourced 'parse_args -s abc; validate_inputs'
assert_fails "validate_inputs rejects zero scale (0)" \
  run_sourced 'parse_args -s 0; validate_inputs'
assert_fails "validate_inputs rejects zero fractional scale (0.0)" \
  run_sourced 'parse_args -s 0.0; validate_inputs'
assert_fails "validate_inputs rejects negative scale (-1.5)" \
  run_sourced 'parse_args -s -1.5; validate_inputs'
assert_fails "validate_inputs rejects leading-zero scale (01.5)" \
  run_sourced 'parse_args -s 01.5; validate_inputs'
assert_fails "validate_inputs rejects trailing-dot scale (1.)" \
  run_sourced 'parse_args -s 1.; validate_inputs'
assert_fails "validate_inputs rejects leading-dot scale (.5)" \
  run_sourced 'parse_args -s .5; validate_inputs'
assert_fails "validate_inputs rejects out-of-range RDP proxy port" \
  run_sourced 'parse_args --proxy-rdp-host-port 70000; validate_inputs'
assert_fails "validate_inputs rejects out-of-range SSH proxy port" \
  run_sourced 'parse_args --proxy-ssh-host-port 0; validate_inputs'
assert_fails "validate_inputs rejects identical RDP and SSH proxy ports" \
  run_sourced 'parse_args --proxy-rdp-host-port 3389 --proxy-ssh-host-port 3389; validate_inputs'
assert_succeeds "validate_inputs accepts valid CPU, memory, memlock, and storage limits" \
  run_sourced 'parse_args --cpu 4 --memory 8GiB --memlock 214748364800 --storage 40GiB; validate_inputs'
assert_succeeds "validate_inputs accepts CPU pin range and percentage memory limit" \
  run_sourced 'parse_args --cpu 0,2-3 --memory 50% --storage 100GB; validate_inputs'
assert_eq "validate_inputs preserves raw byte memlock limit" "214748364800" \
  "$(run_sourced 'parse_args --memlock 214748364800; validate_inputs; printf "%s" "$RESOLVED_MEMLOCK_LIMIT"')"
assert_eq "validate_inputs converts GiB memlock limit to exact bytes" "214748364800" \
  "$(run_sourced 'parse_args --memlock 200GiB; validate_inputs; printf "%s" "$RESOLVED_MEMLOCK_LIMIT"')"
assert_eq "validate_inputs converts MiB and GB memlock limits to exact bytes" "67108864|100000000000" \
  "$(run_sourced 'parse_args --memlock 64MiB; validate_inputs; a="$RESOLVED_MEMLOCK_LIMIT"; parse_args --memlock 100GB; validate_inputs; printf "%s|%s" "$a" "$RESOLVED_MEMLOCK_LIMIT"')"
assert_eq "validate_inputs accepts unlimited memlock (case-insensitive)" "unlimited" \
  "$(run_sourced 'parse_args --memlock UNLIMITED; validate_inputs; printf "%s" "$RESOLVED_MEMLOCK_LIMIT"')"
assert_eq "validate_inputs accepts soft:hard memlock pairs with units and unlimited" "67108864:214748364800|67108864:unlimited" \
  "$(run_sourced 'parse_args --memlock 64MiB:200GiB; validate_inputs; a="$RESOLVED_MEMLOCK_LIMIT"; parse_args --memlock 64MiB:unlimited; validate_inputs; printf "%s|%s" "$a" "$RESOLVED_MEMLOCK_LIMIT"')"
assert_eq "validate_inputs accepts zero memlock limit" "0" \
  "$(run_sourced 'parse_args --memlock 0; validate_inputs; printf "%s" "$RESOLVED_MEMLOCK_LIMIT"')"
assert_fails "validate_inputs rejects percentage memlock limit" \
  run_sourced 'parse_args --memlock 50%; validate_inputs'
assert_fails "validate_inputs rejects negative memlock limit" \
  run_sourced 'parse_args --memlock -1; validate_inputs'
assert_fails "validate_inputs rejects invalid memlock limit" \
  run_sourced 'parse_args --memlock lots; validate_inputs'
assert_fails "validate_inputs rejects leading-zero memlock bytes" \
  run_sourced 'parse_args --memlock 0123; validate_inputs'
assert_fails "validate_inputs rejects memlock soft > hard" \
  run_sourced 'parse_args --memlock 200GiB:64MiB; validate_inputs'
assert_fails "validate_inputs rejects memlock unlimited:finite" \
  run_sourced 'parse_args --memlock unlimited:64MiB; validate_inputs'
assert_fails "validate_inputs rejects malformed memlock colon syntax" \
  run_sourced 'parse_args --memlock 1:2:3; validate_inputs'
assert_fails "validate_inputs rejects empty soft side in memlock" \
  run_sourced 'parse_args --memlock :64MiB; validate_inputs'
assert_fails "validate_inputs rejects empty hard side in memlock" \
  run_sourced 'parse_args --memlock 64MiB:; validate_inputs'
assert_fails "validate_inputs rejects overflowing memlock byte count" \
  run_sourced 'parse_args --memlock 18446744073709551616; validate_inputs'
assert_fails "validate_inputs rejects overflowing memlock unit size" \
  run_sourced 'parse_args --memlock 9999EiB; validate_inputs'
assert_fails "validate_inputs rejects zero CPU limit" \
  run_sourced 'parse_args --cpu 0; validate_inputs'
assert_fails "validate_inputs rejects invalid CPU limit" \
  run_sourced 'parse_args --cpu four; validate_inputs'
assert_fails "validate_inputs rejects invalid memory limit" \
  run_sourced 'parse_args --memory 8X; validate_inputs'
assert_fails "validate_inputs rejects out-of-range percentage memory limit" \
  run_sourced 'parse_args --memory 150%; validate_inputs'
assert_fails "validate_inputs rejects percentage storage limit" \
  run_sourced 'parse_args --storage 50%; validate_inputs'
assert_fails "validate_inputs rejects invalid storage limit" \
  run_sourced 'parse_args --storage lots; validate_inputs'
assert_fails "validate_inputs rejects zero DOWNLOAD_RETRIES" \
  run_sourced 'DOWNLOAD_RETRIES=0; validate_inputs'
assert_fails "validate_inputs rejects non-numeric DOWNLOAD_RETRIES" \
  run_sourced 'DOWNLOAD_RETRIES=five; validate_inputs'
assert_fails "validate_inputs rejects negative DOWNLOAD_RETRY_DELAY" \
  run_sourced 'DOWNLOAD_RETRY_DELAY=-1; validate_inputs'

section "Download Retry & Backoff"

assert_eq "retry_cmd defaults to 5 attempts and 5s initial delay" "5|5" \
  "$(run_sourced 'printf "%s|%s" "$DOWNLOAD_RETRIES" "$DOWNLOAD_RETRY_DELAY"')"

assert_eq "retry_cmd succeeds after transient failures" "3" \
  "$(run_sourced '
    DOWNLOAD_RETRIES=5
    DOWNLOAD_RETRY_DELAY=0
    TMP_CNT="$(mktemp)"
    trap "rm -f \"$TMP_CNT\"" EXIT
    echo 0 > "$TMP_CNT"
    flaky() {
      local n=$(( $(cat "$TMP_CNT") + 1 ))
      echo "$n" > "$TMP_CNT"
      (( n >= 3 ))
    }
    retry_cmd "flaky download" flaky 2>/dev/null
    cat "$TMP_CNT"
  ')"

assert_eq "retry_cmd stops after max attempts and propagates exit code" "5|42" \
  "$(run_sourced '
    DOWNLOAD_RETRIES=5
    DOWNLOAD_RETRY_DELAY=0
    TMP_CNT="$(mktemp)"
    trap "rm -f \"$TMP_CNT\"" EXIT
    echo 0 > "$TMP_CNT"
    always_fail() {
      echo $(( $(cat "$TMP_CNT") + 1 )) > "$TMP_CNT"
      return 42
    }
    rc=0
    retry_cmd "broken download" always_fail 2>/dev/null || rc=$?
    printf "%s|%s" "$(cat "$TMP_CNT")" "$rc"
  ')"

section "SSH Authorized Keys Resolution"

TMP_KEY_FILE="$(mktemp)"
trap 'rm -f "$TMP_KEY_FILE"' EXIT
cat <<'EOF' >"$TMP_KEY_FILE"
# comment line

ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyOne user1@host
ssh-rsa AAAAB3NzaC1yc2EAAAADAQABAAABgQTestKeyTwo user2@host
EOF

assert_eq "resolve_authorized_keys loads file, literal, options, env, and deduplicates" "4" \
  "$(SSH_AUTHORIZED_KEYS="ecdsa-sha2-nistp256 AAAAE2VjZHNhLXNoYTItbmlzdHAyNTYAAAAITestKeyFour user4@host" \
    run_sourced "parse_args -k '${TMP_KEY_FILE}' -k 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyOne user1@host' -k 'restrict,port-forwarding ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAITestKeyThree user3@host'; resolve_authorized_keys; printf '%s' \"\${#RESOLVED_AUTHORIZED_KEYS[@]}\"")"

assert_eq "resolve_authorized_keys expands literal leading tilde" "2" \
  "$(TMP_FAKE_HOME="$(mktemp -d)" && mkdir -p "${TMP_FAKE_HOME}/.ssh" && cp "$TMP_KEY_FILE" "${TMP_FAKE_HOME}/.ssh/id_test.pub" && HOME="$TMP_FAKE_HOME" run_sourced 'parse_args -k "~/.ssh/id_test.pub"; resolve_authorized_keys; printf "%s" "${#RESOLVED_AUTHORIZED_KEYS[@]}"' && rm -rf "$TMP_FAKE_HOME")"

assert_fails "resolve_authorized_keys rejects missing key file" \
  run_sourced 'parse_args -k /nonexistent/path/id_ed25519.pub; resolve_authorized_keys'
assert_fails "resolve_authorized_keys rejects invalid key text" \
  run_sourced 'parse_args -k "not-a-valid-ssh-key"; resolve_authorized_keys'

section "GPU & VA-API Resolution"

assert_eq "resolve_gpu_specs --no-gpu produces zero devices" "0|false|false" \
  "$(run_sourced 'parse_args --no-gpu; resolve_gpu_specs; printf "%s|%s|%s" "${#RESOLVED_GPU_DEVICES[@]}" "$NVIDIA_ENABLED" "$ATTACHED_ALL_GPUS"')"

assert_eq "resolve_gpu_specs id:0 attaches DRM card 0" "gputype=physical id=0 mode=0666" \
  "$(run_sourced 'parse_args --gpu id:0; resolve_gpu_specs; printf "%s" "${RESOLVED_GPU_DEVICES[0]}"')"

assert_fails "resolve_gpu_specs rejects invalid spec" \
  run_sourced 'parse_args --gpu bogus-gpu; resolve_gpu_specs'
assert_fails "resolve_gpu_specs rejects missing PCI device" \
  run_sourced 'parse_args --gpu pci:0000:ff:1f.7; resolve_gpu_specs'

assert_eq "resolve_vaapi_support --no-vaapi disables VA-API" "false|disabled" \
  "$(run_sourced 'parse_args --no-vaapi; resolve_vaapi_support; printf "%s|%s" "$VAAPI_ENABLED" "$VAAPI_SUMMARY"')"

assert_eq "resolve_vaapi_support detects AMD + Intel + NVIDIA vendors" "true|amd,intel,nvidia-decode" \
  "$(run_sourced 'ATTACHED_ALL_GPUS=false; ATTACHED_GPU_VENDORS=(0x1002 0x8086 0x10de); VAAPI_SPEC=auto; resolve_vaapi_support; printf "%s|%s" "$VAAPI_ENABLED" "$VAAPI_SUMMARY"')"

assert_fails "resolve_vaapi_support rejects invalid spec" \
  run_sourced 'VAAPI_SPEC=invalid; resolve_vaapi_support'
assert_fails "resolve_vaapi_support rejects missing render node" \
  run_sourced 'VAAPI_SPEC=/dev/dri/renderD999; resolve_vaapi_support'

# Host-hardware-dependent GPU/VA-API unit checks (skipped if host lacks hardware)
if [[ -d /dev/dri ]] && compgen -G "/dev/dri/renderD*" >/dev/null; then
  assert_succeeds "resolve_gpu_specs --gpu all succeeds on host with /dev/dri" \
    run_sourced 'parse_args --gpu all; resolve_gpu_specs; (( ${#RESOLVED_GPU_DEVICES[@]} >= 1 ))'
else
  skip "resolve_gpu_specs --gpu all on host /dev/dri" "no /dev/dri/renderD* devices present on host"
fi

if run_sourced 'host_has_nvidia_gpu'; then
  assert_eq "resolve_gpu_specs --gpu nvidia enables NVIDIA runtime on host" "true" \
    "$(run_sourced 'parse_args --gpu nvidia; resolve_gpu_specs; printf "%s" "$NVIDIA_ENABLED"')"
else
  skip "resolve_gpu_specs --gpu nvidia on host" "no NVIDIA GPU detected on host"
fi

section "Host Timezone Detection & Resolution"

assert_eq "resolve_effective_options normalizes HOST_TIMEZONE=TRUE to true" "true" \
  "$(run_sourced 'HOST_TIMEZONE=TRUE; resolve_effective_options; printf "%s" "$HOST_TIMEZONE"')"
assert_eq "resolve_effective_options normalizes HOST_TIMEZONE=FALSE to false" "false" \
  "$(run_sourced 'HOST_TIMEZONE=FALSE; resolve_effective_options; printf "%s" "$HOST_TIMEZONE"')"
assert_fails "resolve_effective_options rejects invalid HOST_TIMEZONE" \
  run_sourced 'HOST_TIMEZONE=bogus; resolve_effective_options'

assert_succeeds "is_valid_timezone_name accepts UTC, Area/Location, 3-part, and Etc/GMT+- zones" \
  run_sourced 'for tz in UTC Etc/UTC Europe/Vienna America/Argentina/Buenos_Aires Etc/GMT+5 Etc/GMT-2; do is_valid_timezone_name "$tz"; done'
assert_fails "is_valid_timezone_name rejects empty string" \
  run_sourced 'is_valid_timezone_name ""'
assert_fails "is_valid_timezone_name rejects n/a" \
  run_sourced 'is_valid_timezone_name "n/a"'
assert_fails "is_valid_timezone_name rejects leading slash" \
  run_sourced 'is_valid_timezone_name "/etc/passwd"'
assert_fails "is_valid_timezone_name rejects parent directory traversal" \
  run_sourced 'is_valid_timezone_name "Europe/../UTC"'
assert_fails "is_valid_timezone_name rejects dot segment" \
  run_sourced 'is_valid_timezone_name "Europe/./Vienna"'
assert_fails "is_valid_timezone_name rejects whitespace" \
  run_sourced 'is_valid_timezone_name "Europe/Vienna extra"'

TMP_TZ_DIR="$(mktemp -d)"
mkdir -p "${TMP_TZ_DIR}/usr/share/zoneinfo/Europe" \
  "${TMP_TZ_DIR}/usr/share/zoneinfo/posix/America/Argentina" \
  "${TMP_TZ_DIR}/usr/share/zoneinfo/right/Etc"
touch "${TMP_TZ_DIR}/usr/share/zoneinfo/Europe/Vienna" \
  "${TMP_TZ_DIR}/usr/share/zoneinfo/posix/America/Argentina/Buenos_Aires" \
  "${TMP_TZ_DIR}/usr/share/zoneinfo/right/Etc/GMT+5"
ln -s "${TMP_TZ_DIR}/usr/share/zoneinfo/Europe/Vienna" "${TMP_TZ_DIR}/localtime-standard"
ln -s "${TMP_TZ_DIR}/usr/share/zoneinfo/posix/America/Argentina/Buenos_Aires" "${TMP_TZ_DIR}/localtime-posix"
ln -s "${TMP_TZ_DIR}/usr/share/zoneinfo/right/Etc/GMT+5" "${TMP_TZ_DIR}/localtime-right"
touch "${TMP_TZ_DIR}/localtime-regular"
cat <<'EOF' >"${TMP_TZ_DIR}/timezone-valid"
# Host timezone comment
  Asia/Tokyo
EOF
printf '../etc/passwd\n' >"${TMP_TZ_DIR}/timezone-invalid"

assert_eq "detect_host_timezone extracts standard zoneinfo symlink" "Europe/Vienna" \
  "$(run_sourced "HOST_LOCALTIME_PATH='${TMP_TZ_DIR}/localtime-standard' HOST_TIMEZONE_FILE='${TMP_TZ_DIR}/nonexistent' detect_host_timezone")"
assert_eq "detect_host_timezone extracts posix/ 3-part zoneinfo symlink" "America/Argentina/Buenos_Aires" \
  "$(run_sourced "HOST_LOCALTIME_PATH='${TMP_TZ_DIR}/localtime-posix' HOST_TIMEZONE_FILE='${TMP_TZ_DIR}/nonexistent' detect_host_timezone")"
assert_eq "detect_host_timezone extracts right/ Etc/GMT+5 zoneinfo symlink" "Etc/GMT+5" \
  "$(run_sourced "HOST_LOCALTIME_PATH='${TMP_TZ_DIR}/localtime-right' HOST_TIMEZONE_FILE='${TMP_TZ_DIR}/nonexistent' detect_host_timezone")"
assert_eq "detect_host_timezone falls back to /etc/timezone when localtime is a regular file" "Asia/Tokyo" \
  "$(run_sourced "HOST_LOCALTIME_PATH='${TMP_TZ_DIR}/localtime-regular' HOST_TIMEZONE_FILE='${TMP_TZ_DIR}/timezone-valid' detect_host_timezone")"
assert_fails "detect_host_timezone rejects traversal in /etc/timezone" \
  run_sourced "HOST_LOCALTIME_PATH='${TMP_TZ_DIR}/localtime-regular' HOST_TIMEZONE_FILE='${TMP_TZ_DIR}/timezone-invalid' detect_host_timezone"
assert_fails "detect_host_timezone fails when no timezone source exists" \
  run_sourced "HOST_LOCALTIME_PATH='${TMP_TZ_DIR}/missing-localtime' HOST_TIMEZONE_FILE='${TMP_TZ_DIR}/missing-timezone' detect_host_timezone"

rm -rf "$TMP_TZ_DIR"

assert_eq "resolve_host_timezone skips detection when --no-host-timezone is set" "" \
  "$(run_sourced 'parse_args --no-host-timezone; resolve_host_timezone; printf "%s" "$RESOLVED_HOST_TIMEZONE"')"

if HOST_TZ_UNIT="$(run_sourced 'detect_host_timezone' 2>/dev/null || true)" && [[ -n "$HOST_TZ_UNIT" ]]; then
  assert_eq "resolve_host_timezone detects host timezone by default" "$HOST_TZ_UNIT" \
    "$(run_sourced 'parse_args; resolve_host_timezone; printf "%s" "$RESOLVED_HOST_TIMEZONE"')"
else
  skip "resolve_host_timezone on current host" "host timezone could not be detected on this machine"
fi

section "Static Regression Guards"

ANSIBLE_DIR="$SCRIPT_DIR/../ansible"
SCRIPT_TEXT="$(cat "$SETUP_SCRIPT" "$REPO_ROOT"/lib/*.sh "$ANSIBLE_DIR"/roles/*/{templates/*.j2,tasks/*.yml,files/master_preferences,files/*.sh,defaults/*.yml} "$ANSIBLE_DIR"/roles/first_login/files/init_kwallet.py "$ANSIBLE_DIR/site.yml")"
assert_package() {
  local role=fedora
  [[ "$2" == dev ]] && role=development
  assert_succeeds "$1" grep -Fxq -- "  - $3" "$ANSIBLE_DIR/roles/$role/defaults/main.yml"
}
assert_not_contains "no legacy password.txt reference" "$SCRIPT_TEXT" "password.txt"
assert_not_contains "no legacy start-krdp.sh wrapper reference" "$SCRIPT_TEXT" "start-krdp.sh"
assert_not_contains "no legacy RDP_PASSWORD variable" "$SCRIPT_TEXT" "RDP_PASSWORD"
assert_contains "KRdp PAM SystemUserEnabled=true configured" "$SCRIPT_TEXT" "SystemUserEnabled=true"
assert_contains "KRdp systemd drop-in sets NoNewPrivileges=false" "$SCRIPT_TEXT" "NoNewPrivileges=false"
assert_contains "ssh-agent uses lazy socket activation" "$SCRIPT_TEXT" 'enable, --now, ssh-agent.socket'
assert_not_contains "ssh-agent service is not forced on at boot" "$SCRIPT_TEXT" 'enable, --now, ssh-agent.service'
assert_contains "SSH client automatically adds keys to the agent" "$SCRIPT_TEXT" 'AddKeysToAgent yes'
assert_contains "sshd hardening drop-in uses 10- prefix" "$SCRIPT_TEXT" "/etc/ssh/sshd_config.d/10-hardened.conf"
assert_contains "sshd disallows root login" "$SCRIPT_TEXT" "PermitRootLogin no"
assert_contains "sshd disables password auth" "$SCRIPT_TEXT" "PasswordAuthentication no"
assert_contains "sshd requires publickey auth" "$SCRIPT_TEXT" "AuthenticationMethods publickey"
assert_package "openssh-server installed in core packages" core "openssh-server"
assert_package "plasma-discover installed in core packages" core "plasma-discover"
assert_package "plasma-discover-packagekit installed in core packages" core "plasma-discover-packagekit"
assert_package "plasma-discover-flatpak installed in core packages" core "plasma-discover-flatpak"
assert_contains "Flathub Flatpak remote configured when flatpak is installed" "$SCRIPT_TEXT" "flatpak remote-add --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo"
assert_package "fedora-appstream-metadata installed in core packages" core "fedora-appstream-metadata"
assert_package "ffmpeg-free installed in core packages" core "ffmpeg-free"
assert_contains "VS Code repository configured" "$SCRIPT_TEXT" "https://packages.microsoft.com/yumrepos/vscode"
assert_contains "install_antigravity_app function present" "$SCRIPT_TEXT" "install_antigravity_app()"
assert_contains "install_antigravity_cli function present" "$SCRIPT_TEXT" "install_antigravity_cli()"
assert_contains "install_antigravity_app extracts icon.png from app.asar" "$SCRIPT_TEXT" "/opt/antigravity/resources/app.asar"
assert_contains "install_antigravity_app installs icon into hicolor and pixmaps" "$SCRIPT_TEXT" "/usr/share/pixmaps/antigravity.png"
assert_contains "install_antigravity_app refreshes hicolor icon cache" "$SCRIPT_TEXT" "gtk-update-icon-cache -f /usr/share/icons/hicolor"
assert_contains "browser role checks architecture" "$SCRIPT_TEXT" "architecture.stdout"
assert_contains "install_browsers installs chromium and firefox" "$SCRIPT_TEXT" "['chromium', 'firefox']"
assert_contains "install_browsers configures google-chrome.repo" "$SCRIPT_TEXT" "file: google-chrome"
assert_contains "install_browsers installs google-chrome-stable" "$SCRIPT_TEXT" "google-chrome-stable"
assert_contains "install_nonfree_ffmpeg function present" "$SCRIPT_TEXT" "install_nonfree_ffmpeg()"
assert_contains "install_nonfree_ffmpeg swaps ffmpeg-free for ffmpeg" "$SCRIPT_TEXT" "dnf swap -y ffmpeg-free ffmpeg --allowerasing"
assert_contains "install_nonfree_ffmpeg installs x264, x265, fdk-aac" "$SCRIPT_TEXT" "fdk-aac"
assert_package "htop package included in dev tools" dev "htop"
assert_package "netstat comes from the Fedora net-tools RPM" dev "net-tools"
assert_package "nodejs package included in dev tools" dev "nodejs"
assert_package "nodejs-npm package included in dev tools" dev "nodejs-npm"
assert_contains "install_nvm function present" "$SCRIPT_TEXT" "install_nvm()"
assert_contains "nvm selects the newest tag without closing the Git pipe early" "$SCRIPT_TEXT" 'NR == 1 {print $NF}'
assert_contains "install_nvm installs default Node.js LTS via nvm" "$SCRIPT_TEXT" "nvm install --lts && nvm alias default 'lts/*' && nvm use default"
assert_contains "nvm profile.d hook installed for shells" "$SCRIPT_TEXT" "/etc/profile.d/nvm.sh"
assert_contains "nvm environment.d config exposes current-bin for graphical sessions" "$SCRIPT_TEXT" 'PATH=${HOME}/.nvm/current-bin:${HOME}/.npm-global/bin:${PATH}'
assert_contains "cargo profile.d hook installed for shells" "$SCRIPT_TEXT" "/etc/profile.d/cargo.sh"
assert_contains "cargo environment.d config exposes ~/.cargo/bin for graphical sessions" "$SCRIPT_TEXT" 'PATH=${HOME}/.cargo/bin:${PATH}'
assert_package "uv package included in dev tools" dev "uv"
assert_package "conda package included in dev tools" dev "conda"
assert_package "mamba package included in dev tools" dev "mamba"
assert_contains "nvtop installed when INSTALL_CUDA enabled" "$SCRIPT_TEXT" 'if [[ "$INSTALL_CUDA" == true ]]; then'
assert_contains "nvtop package installed via dnf" "$SCRIPT_TEXT" "dnf install -y nvtop"
assert_contains "nvidia-container-toolkit installed for Docker when INSTALL_CUDA enabled" "$SCRIPT_TEXT" 'if [[ "$INSTALL_DOCKER" == true && "$INSTALL_CUDA" == true ]]; then'
assert_contains "install_antigravity_app passes script via bash -c to retry_cmd" "$SCRIPT_TEXT" 'incus exec "$ct" -- bash -c "$install_script"'
assert_contains "install_antigravity_cli uses set -euo pipefail" "$SCRIPT_TEXT" 'set -euo pipefail; tmp="$(mktemp)"'
assert_not_contains "no unescaped tilde stripping bug (#~/)" "$SCRIPT_TEXT" '#~/}'
assert_contains "nvidia-ctk configures Docker runtime" "$SCRIPT_TEXT" "nvidia-ctk runtime configure --runtime=docker"
assert_contains "nvidia-container-runtime sets no-cgroups = true" "$SCRIPT_TEXT" "no-cgroups = true"
assert_contains "kpipewire-vulkan role present" "$SCRIPT_TEXT" "role: kpipewire_vulkan"
assert_contains "kpipewire-vulkan source resolver present" "$SCRIPT_TEXT" "resolve_kpipewire_vulkan_source()"
assert_contains "kpipewire-vulkan workaround points to raldone01/kpipewire" "$SCRIPT_TEXT" "https://github.com/raldone01/kpipewire.git"
assert_contains "kpipewire-vulkan defaults to vulkan-video-encoding-upstream branch" "$SCRIPT_TEXT" 'KPIPEWIRE_VULKAN_BRANCH:-vulkan-video-encoding-upstream'
assert_contains "FFmpeg uses the Vulkan fix fork" "$SCRIPT_TEXT" "https://code.ffmpeg.org/raldone01/FFmpeg.git"
assert_contains "FFmpeg defaults to the scale_vulkan fix" "$SCRIPT_TEXT" 'fix/scale-vulkan-output-size'
assert_contains "FFmpeg clone selects the requested branch" "$SCRIPT_TEXT" 'version: "{{ kpipewire_vulkan_ffmpeg_version }}"'
assert_contains "kpipewire-vulkan enables Vulkan, VA-API, libdrm, x264, openh264 in FFmpeg-git" "$SCRIPT_TEXT" "--enable-libopenh264"
assert_contains "kpipewire-vulkan installs real SPIR-V compiler tools for scale_vulkan" "$SCRIPT_TEXT" $'  - glslang\n  - glslc\n  - spirv-headers-devel'
assert_contains "kpipewire-vulkan installs real openh264-devel and x264-devel" "$SCRIPT_TEXT" $'  - x264-devel\n  - openh264\n  - openh264-devel'
assert_contains "kpipewire-vulkan installs early-boot ldconfig persistence service" "$SCRIPT_TEXT" "/etc/systemd/system/kpipewire-vulkan-ldconfig.service"
assert_contains "kpipewire-vulkan-ldconfig.service runs plain ldconfig -X" "$SCRIPT_TEXT" "ExecStart=/usr/sbin/ldconfig -X"
assert_contains "kpipewire-vulkan-ldconfig.service ordered before sysinit.target" "$SCRIPT_TEXT" "Before=sysinit.target systemd-update-done.service shutdown.target"
assert_contains "kpipewire-vulkan-ldconfig.service enabled for sysinit.target" "$SCRIPT_TEXT" "systemctl enable --now kpipewire-vulkan-ldconfig.service"
assert_contains "kpipewire-vulkan verifies ldconfig -p resolves libKPipeWireRecord.so.6 to /usr/local/lib64" "$SCRIPT_TEXT" 'if [[ "$KPW_RESOLVED" != "/usr/local/lib64/libKPipeWireRecord.so.6" ]]; then'
assert_contains "kpipewire-vulkan verifies krdpserver resolves libKPipeWireRecord.so.6 from /usr/local/lib64" "$SCRIPT_TEXT" 'libKPipeWireRecord.so.6 => /usr/local/lib64/libKPipeWireRecord.so.6'
assert_not_contains "kpipewire-vulkan does not use dummy pwplay_PATH=/bin/true" "$SCRIPT_TEXT" "pwplay_PATH=/bin/true"
assert_not_contains "kpipewire-vulkan does not install dummy noopenh264" "$SCRIPT_TEXT" "noopenh264"
assert_not_contains "core KDE Plasma install does not suppress weak dependencies" "$SCRIPT_TEXT" "install_weak_deps=False"
assert_not_contains "KWallet is not disabled via kwalletrc" "$SCRIPT_TEXT" "Enabled=false"
assert_contains "render_kwallet_init_script function present" "$SCRIPT_TEXT" "render_kwallet_init_script()"
assert_contains "KWallet init sets First Use=false in kwalletrc" "$SCRIPT_TEXT" "First Use=false"
assert_contains "KWallet init uses PBKDF2-HMAC-SHA512 with 50000 iterations" "$SCRIPT_TEXT" 'hashlib.pbkdf2_hmac("sha512", password, salt, PBKDF2_ITERATIONS, dklen=PBKDF2_KEYSIZE)'
assert_contains "KWallet init passes password via stdin to runuser (not argv)" "$SCRIPT_TEXT" 'printf '\''%s'\'' "$USER_PASS" | runuser -u "$USERNAME"'
assert_package "kf6-kwallet installed in core Plasma packages" core "kf6-kwallet"
assert_package "kwalletmanager5 installed in core Plasma packages" core "kwalletmanager5"
assert_package "pam-kwallet installed in core Plasma packages" core "pam-kwallet"
assert_package "kio-extras installed in core Plasma packages" core "kio-extras"
assert_package "konsole-part installed in core Plasma packages" core "konsole-part"
assert_package "ark installed in core Plasma packages" core "ark"
assert_package "spectacle installed in core Plasma packages" core "spectacle"
assert_package "gwenview installed in core Plasma packages" core "gwenview"
assert_package "okular installed in core Plasma packages" core "okular"
assert_package "plasma-systemmonitor installed in core Plasma packages" core "plasma-systemmonitor"
assert_package "xdg-desktop-portal-gtk installed in core Plasma packages" core "xdg-desktop-portal-gtk"
assert_contains "configure_egress_only_acl function present" "$SCRIPT_TEXT" "configure_egress_only_acl()"
assert_contains "egress-only ACL blocks IPv4 RFC 1918 10.0.0.0/8" "$SCRIPT_TEXT" "10.0.0.0/8"
assert_contains "egress-only ACL blocks IPv4 RFC 1918 172.16.0.0/12" "$SCRIPT_TEXT" "172.16.0.0/12"
assert_contains "egress-only ACL blocks IPv4 RFC 1918 192.168.0.0/16" "$SCRIPT_TEXT" "192.168.0.0/16"
assert_contains "egress-only ACL blocks IPv6 ULA fc00::/7" "$SCRIPT_TEXT" "fc00::/7"
assert_contains "egress-only ACL blocks IPv6 link-local fe80::/10" "$SCRIPT_TEXT" "fe80::/10"
assert_contains "attach_rpm_cache function present" "$SCRIPT_TEXT" "attach_rpm_cache()"
assert_contains "detach_rpm_cache function present" "$SCRIPT_TEXT" "detach_rpm_cache()"
assert_contains "DNF5 keepcache enabled for RPM cache" "$SCRIPT_TEXT" "keepcache=True"
assert_contains "detect_host_timezone function present" "$SCRIPT_TEXT" "detect_host_timezone()"
assert_contains "resolve_host_timezone function present" "$SCRIPT_TEXT" "resolve_host_timezone()"
assert_contains "configure_container_timezone function present" "$SCRIPT_TEXT" "configure_container_timezone()"
assert_package "tzdata installed in core packages" core "tzdata"
assert_contains "configure_container_timezone sets timezone via timedatectl with symlink fallback" "$SCRIPT_TEXT" 'timedatectl set-timezone "$HOST_TZ"'
assert_contains "render_kwin_output_config function present" "$SCRIPT_TEXT" "render_kwin_output_config()"
assert_contains "pre-seeds kwinoutputconfig.json for virtual display scaling" "$SCRIPT_TEXT" "/.config/kwinoutputconfig.json"
assert_not_contains "kwin_wayland_wrapper --virtual does not pass --scale" "$SCRIPT_TEXT" "kwin_wayland_wrapper --xwayland --virtual --width \${WIDTH} --height \${HEIGHT} --scale"
assert_contains "polkit power rule installed for headless container reboot/poweroff" "$SCRIPT_TEXT" "/etc/polkit-1/rules.d/50-container-power.rules"
assert_contains "polkit power rule grants org.freedesktop.login1.reboot" "$SCRIPT_TEXT" 'action.id === "org.freedesktop.login1.reboot"'
assert_contains "polkit power rule grants org.freedesktop.login1.power-off" "$SCRIPT_TEXT" 'action.id === "org.freedesktop.login1.power-off"'
assert_contains "polkit software rule installed for headless Flatpak and Discover" "$SCRIPT_TEXT" "/etc/polkit-1/rules.d/50-container-software.rules"
assert_contains "polkit software rule grants org.freedesktop.Flatpak.* for container wheel user" "$SCRIPT_TEXT" 'action.id.indexOf("org.freedesktop.Flatpak.") === 0'
assert_contains "polkit software rule grants org.freedesktop.packagekit.* for Discover" "$SCRIPT_TEXT" 'action.id.indexOf("org.freedesktop.packagekit.") === 0'
assert_contains "NetworkManager disabled and masked to prevent Discover/PackageKit offline state" "$SCRIPT_TEXT" 'for nm_unit in NetworkManager.service NetworkManager-wait-online.service NetworkManager-dispatcher.service; do'
assert_contains "plasma-headless-session.service uses Restart=always for logout recovery" "$SCRIPT_TEXT" "Restart=always"
assert_contains "systemd user session/KRdp units disable start burst limits" "$SCRIPT_TEXT" "StartLimitIntervalSec=0"
assert_contains "KRdp drop-in pulls in portal services before starting" "$SCRIPT_TEXT" "Wants=xdg-desktop-portal.service plasma-xdg-desktop-portal-kde.service"
assert_contains "openssl3-libs installed by default on Fedora 45+" "$SCRIPT_TEXT" "['openssl3-libs'] if ansible_facts.distribution_major_version | int >= 45"
assert_contains "VS Code and Antigravity pinned to Kickoff Start Menu Favorites" "$SCRIPT_TEXT" "kicker-extra-favoritesrc"
assert_contains "VS Code desktop launcher checked for Kickoff pinning" "$SCRIPT_TEXT" "com.microsoft.VSCode.desktop"
assert_contains "Antigravity desktop launcher checked for Kickoff pinning" "$SCRIPT_TEXT" "antigravity.desktop"
assert_contains "Firefox policy disables Fedora default bookmarks" "$SCRIPT_TEXT" '"NoDefaultBookmarks": true'
assert_contains "Chromium master_preferences opts out of Fedora start page" "$SCRIPT_TEXT" '"homepage_is_newtabpage": true'
assert_contains ".gitignore ignores .rpm-cache/" "$(cat "${REPO_ROOT}/.gitignore" 2>/dev/null || true)" ".rpm-cache/"

section "KDE Virtual Output Scale & Fractional Scale (KWin)"

cleanup_kwin_test_dir() {
  local dir="$1"
  if [[ -d "${dir}/runtime/doc" ]]; then
    fusermount3 -u "${dir}/runtime/doc" >/dev/null 2>&1 ||
      fusermount -u "${dir}/runtime/doc" >/dev/null 2>&1 ||
      umount "${dir}/runtime/doc" >/dev/null 2>&1 || true
  fi
  rm -rf "$dir"
}

if ! command -v kwin_wayland >/dev/null 2>&1; then
  skip "KDE kwin_wayland scale tests" "'kwin_wayland' is not installed on host"
elif ! command -v kscreen-doctor >/dev/null 2>&1; then
  skip "KDE kwin_wayland scale tests" "'kscreen-doctor' is not installed on host"
elif ! command -v python3 >/dev/null 2>&1; then
  skip "KDE kwin_wayland scale tests" "'python3' is not installed on host"
else
  # Preflight: verify this host environment can actually start a headless
  # kwin_wayland --virtual session and query it via kscreen-doctor -j.
  # Hosts running as root, over headless SSH, without EGL/DRM, or with an
  # incompatible KWin build will skip cleanly here (the integration suite
  # still runs these same tests inside the Fedora KDE container).
  KWIN_PREFLIGHT_DIR="$(mktemp -d)"
  mkdir -p "${KWIN_PREFLIGHT_DIR}/runtime" "${KWIN_PREFLIGHT_DIR}/config"
  chmod 700 "${KWIN_PREFLIGHT_DIR}/runtime"
  KWIN_PREFLIGHT_SOCK="test-kwin-preflight-$$"
  cat <<EOF >"${KWIN_PREFLIGHT_DIR}/probe.sh"
#!/usr/bin/env bash
for _ in \$(seq 1 30); do
  if WAYLAND_DISPLAY='${KWIN_PREFLIGHT_SOCK}' QT_QPA_PLATFORM=wayland kscreen-doctor -j >'${KWIN_PREFLIGHT_DIR}/kscreen.json' 2>/dev/null && grep -q '"outputs"' '${KWIN_PREFLIGHT_DIR}/kscreen.json'; then
    exit 0
  fi
  sleep 0.1
done
exit 1
EOF
  chmod +x "${KWIN_PREFLIGHT_DIR}/probe.sh"
  env -u WAYLAND_DISPLAY -u DISPLAY -u QT_QPA_PLATFORM -u DBUS_SESSION_BUS_ADDRESS \
    XDG_RUNTIME_DIR="${KWIN_PREFLIGHT_DIR}/runtime" \
    XDG_CONFIG_HOME="${KWIN_PREFLIGHT_DIR}/config" \
    timeout 15 kwin_wayland \
    --virtual --width 1920 --height 1080 \
    --socket "${KWIN_PREFLIGHT_SOCK}" --no-lockscreen \
    --exit-with-session "${KWIN_PREFLIGHT_DIR}/probe.sh" >"${KWIN_PREFLIGHT_DIR}/kwin.log" 2>&1 || true

  if [[ ! -s "${KWIN_PREFLIGHT_DIR}/kscreen.json" ]] || ! grep -q '"outputs"' "${KWIN_PREFLIGHT_DIR}/kscreen.json"; then
    KWIN_PREFLIGHT_ERR="$(head -n 1 "${KWIN_PREFLIGHT_DIR}/kwin.log" 2>/dev/null | tr -d '\r' || true)"
    cleanup_kwin_test_dir "${KWIN_PREFLIGHT_DIR}"
    skip "KDE kwin_wayland scale tests" "host kwin_wayland --virtual / kscreen-doctor unavailable${KWIN_PREFLIGHT_ERR:+ (${KWIN_PREFLIGHT_ERR})}"
  else
    cleanup_kwin_test_dir "${KWIN_PREFLIGHT_DIR}"
    for test_scale in 1 1.25 1.5 1.75 2; do
      KWIN_TEST_DIR="$(mktemp -d)"
      mkdir -p "${KWIN_TEST_DIR}/runtime" "${KWIN_TEST_DIR}/config"
      chmod 700 "${KWIN_TEST_DIR}/runtime"
      KWIN_SAFE_SCALE="${test_scale//./_}"
      KWIN_SOCK="test-kwin-scale-$$-${KWIN_SAFE_SCALE}"
      run_sourced "render_kwin_output_config 3840 2160 '${test_scale}'" >"${KWIN_TEST_DIR}/config/kwinoutputconfig.json"
      cat <<EOF >"${KWIN_TEST_DIR}/probe.sh"
#!/usr/bin/env bash
for _ in \$(seq 1 30); do
  if WAYLAND_DISPLAY='${KWIN_SOCK}' QT_QPA_PLATFORM=wayland kscreen-doctor -j >'${KWIN_TEST_DIR}/kscreen.json' 2>/dev/null && grep -q '"outputs"' '${KWIN_TEST_DIR}/kscreen.json'; then
    exit 0
  fi
  sleep 0.1
done
exit 1
EOF
      chmod +x "${KWIN_TEST_DIR}/probe.sh"
      env -u WAYLAND_DISPLAY -u DISPLAY -u QT_QPA_PLATFORM -u DBUS_SESSION_BUS_ADDRESS \
        XDG_RUNTIME_DIR="${KWIN_TEST_DIR}/runtime" \
        XDG_CONFIG_HOME="${KWIN_TEST_DIR}/config" \
        timeout 20 kwin_wayland \
        --virtual --width 3840 --height 2160 \
        --socket "${KWIN_SOCK}" --no-lockscreen \
        --exit-with-session "${KWIN_TEST_DIR}/probe.sh" >/dev/null 2>&1 || true

      if [[ -s "${KWIN_TEST_DIR}/kscreen.json" ]]; then
        KWIN_CHECK="$(
          python3 - "${KWIN_TEST_DIR}/kscreen.json" "${test_scale}" <<'PYEOF'
import json, sys
with open(sys.argv[1]) as f:
    data = json.load(f)
expected_scale = float(sys.argv[2])
out = data["outputs"][0]
actual_scale = float(out["scale"])
mode_size = out["modes"][0]["size"]
logical = data["screen"]["currentSize"]
exp_w = round(3840 / expected_scale)
exp_h = round(2160 / expected_scale)
ok = (
    mode_size["width"] == 3840
    and mode_size["height"] == 2160
    and abs(actual_scale - expected_scale) < 1e-4
    and abs(logical["width"] - exp_w) <= 1
    and abs(logical["height"] - exp_h) <= 1
)
status = "OK" if ok else "MISMATCH"
print(f"{status}|mode={mode_size['width']}x{mode_size['height']}|scale={actual_scale}|logical={logical['width']}x{logical['height']}|expected_logical={exp_w}x{exp_h}")
PYEOF
        )"
        if [[ "$KWIN_CHECK" == OK\|* ]]; then
          pass "KDE kwin_wayland accepts scale ${test_scale} (${KWIN_CHECK#OK|})"
        else
          fail "KDE kwin_wayland accepts scale ${test_scale}" "$KWIN_CHECK"
        fi
      else
        fail "KDE kwin_wayland accepts scale ${test_scale}" "kscreen-doctor -j did not produce output"
      fi
      cleanup_kwin_test_dir "${KWIN_TEST_DIR}"
    done
  fi
fi

section "KDE Wallet Initialization (KWallet / ksecretd)"

if ! command -v python3 >/dev/null 2>&1; then
  skip "KWallet initialization tests" "'python3' is not installed on host"
elif ! command -v busctl >/dev/null 2>&1; then
  skip "KWallet initialization tests" "'busctl' is not installed on host"
elif ! command -v systemd-socket-activate >/dev/null 2>&1 || ! command -v dbus-broker-launch >/dev/null 2>&1; then
  skip "KWallet initialization tests" "'systemd-socket-activate' or 'dbus-broker-launch' not installed on host"
elif [[ ! -x /usr/bin/ksecretd && ! -x /usr/bin/kwalletd6 ]]; then
  skip "KWallet initialization tests" "neither /usr/bin/ksecretd nor /usr/bin/kwalletd6 is installed on host"
elif [[ -z "${XDG_RUNTIME_DIR:-}" || ! -d "${XDG_RUNTIME_DIR:-}" ]]; then
  skip "KWallet initialization tests" "XDG_RUNTIME_DIR unavailable for isolated dbus-broker-launch"
else
  KWALLET_TEST_DIR="$(mktemp -d)"
  KWALLET_INIT_SCRIPT_FILE="${KWALLET_TEST_DIR}/init_kwallet.py"
  run_sourced 'render_kwallet_init_script' >"${KWALLET_INIT_SCRIPT_FILE}"

  KWALLET_BUS_SOCK="${KWALLET_TEST_DIR}/bus"
  systemd-socket-activate \
    -E "XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR}" \
    -E "PATH" \
    -l "${KWALLET_BUS_SOCK}" \
    -- dbus-broker-launch --scope user >/dev/null 2>&1 &
  KWALLET_BUS_PID=$!

  KWALLET_BUS_READY=false
  for _ in $(seq 1 20); do
    if [[ -S "${KWALLET_BUS_SOCK}" ]]; then
      KWALLET_BUS_READY=true
      break
    fi
    sleep 0.1
  done

  if [[ "$KWALLET_BUS_READY" != true ]]; then
    skip "KWallet initialization tests" "isolated user D-Bus socket did not start on host"
  else
    KWALLET_HOME="${KWALLET_TEST_DIR}/home"
    mkdir -p "${KWALLET_HOME}"
    KWALLET_PW="TestWalletPass!987"

    assert_succeeds "render_kwallet_init_script creates kdewallet encrypted with user password" \
      bash -c "printf '%s' '${KWALLET_PW}' | env -i HOME='${KWALLET_HOME}' USER='${USER:-testuser}' PATH='${PATH}' LANG=C.UTF-8 XDG_RUNTIME_DIR='${KWALLET_TEST_DIR}' DBUS_SESSION_BUS_ADDRESS='unix:path=${KWALLET_BUS_SOCK}' python3 '${KWALLET_INIT_SCRIPT_FILE}'"

    assert_succeeds "kdewallet.salt exists and is 56 bytes" \
      test "$(stat -c %s "${KWALLET_HOME}/.local/share/kwalletd/kdewallet.salt" 2>/dev/null || echo 0)" -eq 56
    assert_succeeds "kdewallet.kwl exists and is non-empty" \
      test -s "${KWALLET_HOME}/.local/share/kwalletd/kdewallet.kwl"
    assert_contains "kwalletrc sets First Use=false" \
      "$(cat "${KWALLET_HOME}/.config/kwalletrc" 2>/dev/null || true)" "First Use=false"
    assert_contains "kwalletrc sets Enabled=true" \
      "$(cat "${KWALLET_HOME}/.config/kwalletrc" 2>/dev/null || true)" "Enabled=true"
    assert_contains "kwalletrc sets Default Wallet=kdewallet" \
      "$(cat "${KWALLET_HOME}/.config/kwalletrc" 2>/dev/null || true)" "Default Wallet=kdewallet"

    assert_succeeds "existing kdewallet unlocks with matching user password" \
      bash -c "printf '%s' '${KWALLET_PW}' | env -i HOME='${KWALLET_HOME}' USER='${USER:-testuser}' PATH='${PATH}' LANG=C.UTF-8 XDG_RUNTIME_DIR='${KWALLET_TEST_DIR}' DBUS_SESSION_BUS_ADDRESS='unix:path=${KWALLET_BUS_SOCK}' python3 '${KWALLET_INIT_SCRIPT_FILE}'"

    assert_fails "existing kdewallet rejects wrong password" \
      bash -c "printf '%s' 'WrongPassword!000' | env -i HOME='${KWALLET_HOME}' USER='${USER:-testuser}' PATH='${PATH}' LANG=C.UTF-8 XDG_RUNTIME_DIR='${KWALLET_TEST_DIR}' DBUS_SESSION_BUS_ADDRESS='unix:path=${KWALLET_BUS_SOCK}' python3 '${KWALLET_INIT_SCRIPT_FILE}'"
  fi

  kill "${KWALLET_BUS_PID}" 2>/dev/null || true
  wait "${KWALLET_BUS_PID}" 2>/dev/null || true
  rm -rf "${KWALLET_TEST_DIR}"
fi

section "Test Helpers"

if [[ -f "${SCRIPT_DIR}/helpers/cuda-vector-add.cu" ]]; then
  pass "cuda-vector-add.cu helper file exists"
else
  fail "cuda-vector-add.cu helper file exists" "missing tests/helpers/cuda-vector-add.cu"
fi

if [[ -f "${SCRIPT_DIR}/helpers/quadrant-test.qml" && -f "${SCRIPT_DIR}/helpers/rdp-visual-test.c" ]]; then
  pass "quadrant-test.qml and rdp-visual-test.c helper files exist"
else
  fail "quadrant-test.qml and rdp-visual-test.c helper files exist" "missing helper file(s) under tests/helpers/"
fi

if ! command -v gcc >/dev/null 2>&1; then
  skip "compile rdp-visual-test.c" "'gcc' is not installed on host"
elif ! command -v pkg-config >/dev/null 2>&1; then
  skip "compile rdp-visual-test.c" "'pkg-config' is not installed on host"
elif ! pkg-config --exists freerdp3 freerdp-client3 winpr3 2>/dev/null; then
  skip "compile rdp-visual-test.c" "FreeRDP 3 development headers (freerdp-devel) not installed on host"
else
  TMP_BIN="$(mktemp)"
  # shellcheck disable=SC2046
  if gcc -O2 -Wall -Wextra -o "$TMP_BIN" "${SCRIPT_DIR}/helpers/rdp-visual-test.c" $(pkg-config --cflags --libs freerdp3 freerdp-client3 winpr3) 2>&1; then
    pass "compile rdp-visual-test.c against host FreeRDP 3 headers"
  else
    fail "compile rdp-visual-test.c against host FreeRDP 3 headers"
  fi
  rm -f "$TMP_BIN"
fi

print_summary "Unit Tests"
