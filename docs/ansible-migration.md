# Migrating Fedora KDE guests to Ansible

## 1. Establish ownership

Keep Bash for Incus lifecycle, device selection, networking, package repository
bootstrap, source builds, identity, certificates, KWallet and initial desktop
preferences. Move repeatable system configuration to Ansible. Share package
lists and service templates between creation and updates. Never replay the
creation command on an existing guest. Do not remove software when an option
is off. Treat package upgrades as a separate maintenance window.

## 2. Record intent locally

Store a versioned root-owned JSON document at /etc/incus-kde.json in each
guest. Record effective options on creation, including the user, display
and optional software. Read live Incus devices and limits when inspecting
a guest. Incus remains authoritative for those values. No host inventory,
passwords, key material, build paths or cached facts. Use an explicit allowlist
and validate types before passing guest data to Ansible. Reject unsupported
schema versions. Future schema changes need an explicit conversion and tests.
Use an atomic create that refuses to replace an existing document.

## 3. Adopt legacy guests

1. List candidates in the current Incus project. Start a stopped guest explicitly
   or test on a copy with conflicting proxy devices removed.
2. Inspect Fedora identity, local accounts, Plasma service and KWin drop-in.
   Prefer launch width and height over a resized live session. Read scale
   from the virtual output. Require explicit overrides for missing dimensions,
   ambiguous users or missing scale.
3. Compare RPMs and application files with expanded Incus devices, limits,
   proxy addresses and runtime flags. Installed software is evidence of current
   state only. Manual changes, original auto flags, transient cache paths,
   download sources and original passwords cannot be recovered reliably.
4. Review the proposed values, correct guesses and explicitly adopt one guest.
   Adoption writes only the manifest. Refuse unrelated guests and duplicates.
5. Preview the play with check and diff. Review managed files for local edits.
   Snapshot before applying. Verify ports, login, display and preserved user
   state. Run again and expect no further changes. Restore the snapshot if
   needed, accounting for writes since the snapshot and separately mounted data.

## 4. Roll out

Run from the controller over Incus without SSH credentials. Target one running
guest first. Apply packages, SSH and headless session fixes with tags. Reload
changed units without killing an active session. Schedule logout or restart
for changes requiring it. Roll out sequentially only to enrolled running
containers. Report failures and skip stopped or unmanaged instances. Do not
silently adopt new candidates. Keep snapshots under operator control.

## 5. Acceptance and extensions

Test parsing, invalid and ambiguous observations, overrides, duplicate adoption,
check mode, drift repair and repeat runs on a disposable guest. Check the
existing CLI and shell tests. For future fixes add a role task with a state
test, or a numbered migration with a guest-local completion marker written
only after success. Extend management to third-party installers and GPU builds
only with a version probe, explicit source policy and rollback test. Never
infer a trusted installer URL from a guest.

## Implemented ownership and evidence

| Setting or tag | Legacy evidence | Effect on update |
|---|---|---|
| user | Non-root account with matching home, headless Plasma service and krdpserverrc | Selects paths and ownership. Use `--set user=alice` to disambiguate |
| width, height | Virtual KWin service arguments | Render the KWin drop-in with the recorded launch size |
| scale | Virtual-0 in kwinoutputconfig.json | Informational after setup. Never reset live preferences |
| packages | Shared core, development and Docker lists | Ensure selected packages are installed via DNF5 |
| dev_tools | fastfetch, rust-analyzer and cmake RPMs together | Development packages plus shell and Plasma configuration under the environment tag |
| docker | moby-engine | Packages and enabled daemon. Incus nesting remains a host setting |
| browsers, vscode | Both Chromium and Firefox, or the code RPM | Restore Chromium/Firefox and Code using existing repositories |
| cuda, nvidia | cuda-toolkit RPM and expanded nvidia.runtime respectively | Toolkit, nvtop, CUDA environment and selected EGL packages |
| nonfree_ffmpeg | ffmpeg RPM | Select ffmpeg or ffmpeg-free. No forced swaps |
| antigravity, kpipewire_vulkan | App executable and local KPipeWire library | Record only. Use the dedicated Antigravity updater. Source builds remain manual |
| ssh | Repository policy | Replace 10-hardened.conf and reload on change. Ensure working keys before rollout |
| krdp | Repository templates | Maintain session unit, KWin and portal drop-ins and krdpserverrc |
| policy | Repository templates | Maintain the headless power and software polkit rules |
| upgrade | Explicit tag only | Upgrade installed RPMs, including third-party RPMs with configured repositories |

The `packages` tag installs dependencies. Use the full run when enabling a
feature because tags such as `docker` assume those packages already exist.
New installations use Bash to bootstrap RPMs and Ansible for the same
managed files and services as updates. Third-party repository setup, Chrome
installation, nvm installation, hardware workarounds, VA-API detection,
network policy, timezone and Incus changes remain creation-time operations.
Turning on a flag alone does not provision prerequisites such as CUDA
repositories or GPU devices. A missing repository can fail the package task.

## Repeatable acceptance check

Use a disposable copy with no conflicting proxy devices or shared writable
host mounts. Run the unit suite, inspect and adopt, then confirm a second
adoption fails. Record checksums of authorized_keys, the TLS key and certificate
before applying. Change RestartSec in the copy's plasma-headless-session.service.
Run a tagged krdp preview and verify the file still contains the edit. Apply
twice and verify the second recap reports changed=0. Compare checksums and
check both listeners with `ss -ltn`. Run the repository's integration suite
against the copy with opt-outs matching its feature set. Delete only the copy
after verification.
