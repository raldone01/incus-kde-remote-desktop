# Migrating Fedora KDE guests to Ansible

## 1. Establish ownership

The CLI delegates host-specific work to `lib/incus.sh`. This includes the
existing flags, device detection, ACLs, limits, temporary RPM cache and proxies.
Ansible owns the guest lifecycle through three entry points.

- `create.yml` bootstraps Python, installs packages, creates the desktop user,
  applies shared roles, runs first-login setup and finally records enrollment.
  The bootstrap role still calls `lib/installers.sh` for specialized installers,
  including CUDA repository detection, nvm and Antigravity.
- `adopt.yml` collects evidence, previews by default and records settings on
  explicit enrollment. It never runs the first-login role.
- `site.yml` loads each manifest through the configuration role. Guest settings
  stay under `desktop` after strict validation. Never use guest JSON as inventory
  variables or extra vars. Roles own their tasks, package defaults and templates.

Never replay the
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
for changes requiring it. Use `-e desktop_batch=1` for a sequential rollout to enrolled running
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
| antigravity, kpipewire_vulkan | App executable and local KPipeWire library | Use the dedicated Antigravity updater. The vulkan tag maintains enabled source builds |
| ssh_agent | Default on every desktop | Enable the user socket, register the shell and Plasma environment and default to AddKeysToAgent yes |
| ssh | Repository policy | Replace 10-hardened.conf and reload on change. Ensure working keys before rollout |
| krdp | Repository templates | Maintain session unit, KWin and portal drop-ins and krdpserverrc |
| policy | Repository templates | Maintain the headless power and software polkit rules |
| tmpfs | Optional `tmpfs_size_mib` in the guest manifest | Limit an existing /tmp tmpfs to [one eighth of guest RAM, a fixed size or unlimited (0)](../README.md#limit-temporary-storage) |
| upgrade | Opt-in role | Use `--tags upgrade` for RPM upgrades alone or `--tags all,upgrade` to include normal maintenance. All enabled repositories participate |

The `packages` tag installs dependencies. Use the full run when enabling a
feature because tags such as `docker` assume those packages already exist.
New installations share the Fedora, Docker, applications, development, SSH,
KRdp, policy and Vulkan roles with updates. Third-party repository setup, Chrome
installation, nvm installation, hardware workarounds, VA-API detection,
network policy, timezone and Incus changes remain creation-time operations.
Turning on a flag alone does not provision prerequisites such as CUDA
repositories or GPU devices. A missing repository can fail the package task.

## Vulkan source builds

The `kpipewire_vulkan` role uses separate shallow Git checkouts inside
`/var/cache/incus-kde`. The signature includes both revisions, the chosen
subdirectory and the build script. A failed build never writes a new signature.
Removing the cache forces a rebuild. Changing a branch on the remote can
trigger a lengthy compile on the next run. Snapshot the guest first and
restart Plasma afterwards to load the new libraries.

Defaults are in `roles/kpipewire_vulkan/defaults/main.yml` under `ansible/`.
For a custom build, supply trusted controller values on every invocation.
Guest settings never select a Git URL or a host source path. For example,

```bash
ansible-playbook ansible/site.yml --limit work-4k --tags vulkan \
  -e kpipewire_vulkan_local_dir=/home/alice/src/kpipewire
```

With a local source tree the role hashes a temporary archive excluding Git
metadata and build directories. Git mode accepts `kpipewire_vulkan_repo`,
`kpipewire_vulkan_version`, `kpipewire_vulkan_subdir`, `kpipewire_vulkan_ffmpeg_repo` and `kpipewire_vulkan_ffmpeg_version`.
Check mode cannot install missing build tools, activate a new repository
or verify compilation. Keep custom build guests out of an unqualified
fleet run unless they should use the defaults.

## Repeatable acceptance check

The [Molecule scenarios](../tests/README.md#molecule-scenarios) automate
enrollment, drift recovery and fleet isolation on disposable Fedora guests.
Run them individually from the repository root.

```bash
./tests/run-tests.sh --adoption
./tests/run-tests.sh --drift
./tests/run-tests.sh --fleet
```

For a rehearsal with an actual legacy desktop, use a disposable copy with
no conflicting proxy devices or shared writable
host mounts. Run the unit suite, inspect and adopt, then confirm a second
adoption fails. Record checksums of authorized_keys, the TLS key and certificate
before applying. Change RestartSec in the copy's plasma-headless-session.service.
Run a tagged krdp preview and verify the file still contains the edit. Apply
twice and verify the second recap reports changed=0. Compare checksums and
check both listeners with `ss -ltn`. Run the repository's integration suite
against the copy with opt-outs matching its feature set. Delete only the copy
after verification.
