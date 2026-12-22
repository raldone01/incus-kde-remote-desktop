#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# 4. Dev Tools, uv, conda/mamba, ssh-agent & VS Code
# ---------------------------------------------------------------------------
section "Dev Tools, uv, conda/mamba, ssh-agent & VS Code"

if [[ "$SKIP_SSH" != true ]]; then
  assert_succeeds "ssh-agent.socket is enabled" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-enabled ssh-agent.socket
  assert_succeeds "ssh-agent.socket is listening" \
    ct_exec systemctl --user -M "${TARGET_USER}@" is-active ssh-agent.socket
  # shellcheck disable=SC2016
  assert_succeeds "SSH_AUTH_SOCK is exported in login shells" \
    ct_user_exec '[[ -S "${SSH_AUTH_SOCK:-}" ]]'
  # shellcheck disable=SC2016
  assert_succeeds "profile preserves a forwarded agent" \
    ct_user_exec 'export SSH_AUTH_SOCK=/tmp/forwarded-agent; source /etc/profile.d/ssh-agent.sh; [[ "$SSH_AUTH_SOCK" == /tmp/forwarded-agent ]]'
  assert_succeeds "SSH adds used keys to the agent by default" \
    ct_user_exec 'ssh -G -T example.invalid | grep -Ex "addkeystoagent (yes|true)"'
fi

if [[ "$SKIP_DEV_TOOLS" == true ]]; then
  skip "dev tools checks" "skipped by flag (--skip-dev-tools)"
elif requested dev_tools ct_exec rpm -q git fastfetch htop rust cargo uv conda mamba; then
  assert_succeeds "git, fastfetch, htop, uv, conda, mamba, rust, node, npm, and C/C++ build tools installed" \
    ct_user_exec 'command -v git fastfetch htop uv conda mamba micromamba rustc cargo clippy-driver rustfmt node npm npx gcc g++ clang make cmake ninja meson >/dev/null'
  assert_succeeds "system Node.js and npm executables are RPM-managed" \
    ct_exec rpm -q --whatprovides /usr/bin/node /usr/bin/npm
  assert_succeeds "nvm is loaded in user login shell" \
    ct_user_exec 'type nvm >/dev/null 2>&1 && nvm --version >/dev/null'
  # shellcheck disable=SC2016
  assert_succeeds "default node and npm resolve from user-writable nvm installation" \
    ct_user_exec '[[ "$(command -v node)" == "$HOME/.nvm/"* && "$(command -v npm)" == "$HOME/.nvm/"* ]]'
  # shellcheck disable=SC2016
  assert_succeeds "npm global bin directory is writable and on PATH" \
    ct_user_exec 'npm_bin="$(npm prefix -g)/bin"; [[ -w "$npm_bin" && ":$PATH:" == *":$npm_bin:"* ]]'
  # shellcheck disable=SC2016
  assert_succeeds "cargo bin directory (~/.cargo/bin) is on PATH" \
    ct_user_exec '[[ -d "$HOME/.cargo/bin" && ":$PATH:" == *":$HOME/.cargo/bin:"* ]]'
  assert_succeeds "nvm and cargo environment.d configs exist for Plasma graphical sessions" \
    ct_exec test -f "/home/${TARGET_USER}/.config/environment.d/cargo.conf" -a -f "/home/${TARGET_USER}/.config/environment.d/nvm.conf" -a -d "/home/${TARGET_USER}/.nvm/current-bin"
else
  skip "dev tools checks" "dev tools not installed in container (--no-dev-tools)"
fi

if [[ "$SKIP_VSCODE" == true ]]; then
  skip "VS Code check" "skipped by flag (--skip-vscode)"
elif requested vscode ct_exec rpm -q code; then
  assert_succeeds "VS Code (code --version) works" \
    ct_user_exec 'code --version >/dev/null'
  assert_succeeds "VS Code is pinned in Kickoff Start Menu favorites config" \
    ct_exec grep -qE 'com\.microsoft\.VSCode\.desktop|code\.desktop' "/home/${TARGET_USER}/.config/kicker-extra-favoritesrc"
else
  skip "VS Code check" "VS Code not installed in container (--no-vscode)"
fi

if requested antigravity ct_exec test -x /opt/antigravity/antigravity; then
  assert_succeeds "Google Antigravity App launcher and binary installed" \
    ct_exec test -x /opt/antigravity/antigravity -a -x /usr/local/bin/antigravity -a -f /usr/share/applications/antigravity.desktop
  assert_succeeds "Google Antigravity PNG icon extracted to /usr/share/pixmaps/antigravity.png" \
    ct_exec test -s /usr/share/pixmaps/antigravity.png
  assert_contains "Google Antigravity desktop launcher references Icon=antigravity" \
    "$(ct_exec cat /usr/share/applications/antigravity.desktop 2>/dev/null || true)" "Icon=antigravity"
  assert_succeeds "Google Antigravity hicolor theme icon installed" \
    ct_exec bash -c 'compgen -G "/usr/share/icons/hicolor/*/apps/antigravity.png" >/dev/null'
  assert_succeeds "Google Antigravity is pinned in Kickoff Start Menu favorites config" \
    ct_exec grep -q 'antigravity\.desktop' "/home/${TARGET_USER}/.config/kicker-extra-favoritesrc"
  assert_succeeds "Google Antigravity CLI (agy --version) works" \
    ct_user_exec 'agy --version >/dev/null'
else
  skip "Google Antigravity check" "Google Antigravity not installed in container (opt-in via --antigravity)"
fi

assert_contains "Firefox policy opts out of Fedora default bookmarks" \
  "$(ct_exec cat /etc/firefox/policies/policies.json 2>/dev/null || true)" '"NoDefaultBookmarks": true'

# shellcheck disable=SC2016
CT_FEDORA_VER_CORE="$(ct_exec bash -c '. /etc/os-release && printf "%s" "$VERSION_ID"' 2>/dev/null || true)"
if [[ "$CT_FEDORA_VER_CORE" =~ ^[0-9]+$ ]] && ((CT_FEDORA_VER_CORE >= 45)); then
  assert_succeeds "openssl3-libs is installed by default on Fedora ${CT_FEDORA_VER_CORE}" \
    ct_exec rpm -q openssl3-libs
  assert_succeeds "libssl.so.3 is registered in ldconfig" \
    ct_exec bash -c "ldconfig -p | grep -q 'libssl\\.so\\.3'"
fi

if requested browsers ct_exec rpm -q chromium firefox; then
  assert_succeeds "Chromium and Firefox installed" \
    ct_exec rpm -q chromium firefox
  assert_not_contains "Chromium master_preferences removes Fedora start page" \
    "$(ct_exec cat /etc/chromium/master_preferences 2>/dev/null || true)" "fedoraproject.org/start"
  if [[ "$(ct_exec uname -m 2>/dev/null | tr -d '\r\n')" == "x86_64" ]]; then
    assert_succeeds "Google Chrome installed (x86_64)" \
      ct_exec rpm -q google-chrome-stable
  else
    skip "Google Chrome check" "Google Chrome RPM is x86_64-only"
  fi
else
  skip "web browsers check" "browsers not installed in container (opt-in via --browsers)"
fi

if requested nonfree_ffmpeg ct_exec rpm -q ffmpeg; then
  assert_succeeds "RPM Fusion non-free codec tools installed (x264, x265, fdk-aac, lame)" \
    ct_exec rpm -q ffmpeg x264 x265 fdk-aac lame opus-tools svt-av1 gstreamer1-plugins-bad-freeworld gstreamer1-plugins-ugly
  FFMPEG_ENCODERS="$(ct_exec ffmpeg -hide_banner -encoders 2>/dev/null || true)"
  assert_contains "full FFmpeg includes libx264 encoder" "$FFMPEG_ENCODERS" "libx264"
  assert_contains "full FFmpeg includes libx265 encoder" "$FFMPEG_ENCODERS" "libx265"
else
  skip "non-free FFmpeg check" "non-free FFmpeg not installed in container (opt-in via --nonfree-ffmpeg)"
fi
