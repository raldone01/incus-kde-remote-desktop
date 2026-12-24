"""Cross-play checks for the public CLI and state that must survive convergence."""

import json
import os
import subprocess
import sys
import time
from pathlib import Path

from fixture import ROOT, incus, run

directory = Path(os.environ["MOLECULE_EPHEMERAL_DIRECTORY"]) / "guests"
scenario = os.environ["MOLECULE_SCENARIO_NAME"]
names = {p.parent.name: p.read_text() for p in directory.glob("*/name")}
primary = names["primary"]
manifest = "/etc/incus-kde.json"
units = "/home/tester/.config/systemd/user"
session = units + "/plasma-headless-session.service"
policy = "/etc/polkit-1/rules.d/50-container-power.rules"
sshd = "/etc/ssh/sshd_config.d/10-hardened.conf"
state = directory / "primary/before"
agent = "systemctl --user -M tester@"


def guest(command, target="primary"):
    return incus("exec", names[target], "--", "bash", "-ec", command)


def cli(*args, failure=None):
    command = [ROOT / "setup-fedora-kde-rdp.sh", *args]
    result = subprocess.run(
        command,
        check=False,
        cwd=ROOT,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
    )
    if failure:
        assert result.returncode and failure in result.stdout, result.stdout
    elif result.returncode:
        raise RuntimeError(result.stdout)
    return result.stdout


def preserved():
    return guest("""cd /home/tester
        sha256sum .ssh/authorized_keys .config/krdp/tls.{crt,key} .config/dolphinrc .config/kwalletrc .local/share/kwalletd/kdewallet.salt
        getent shadow tester | sha256sum""")


def adoption(prepare):
    if prepare:
        original = json.loads(guest("cat " + manifest))
        guest("su - tester -c 'echo custom-setting=yes >> .config/dolphinrc'")
        # Infer the user's current preference even when it differs from creation.
        guest("""su - tester -c 'export XDG_RUNTIME_DIR=/run/user/$(id -u)
            export DBUS_SESSION_BUS_ADDRESS=unix:path=$XDG_RUNTIME_DIR/bus
            export WAYLAND_DISPLAY=$(systemctl --user show-environment | sed -n "s/^WAYLAND_DISPLAY=//p")
            QT_QPA_PLATFORM=wayland kscreen-doctor output.Virtual-0.scale.1.25'""")
        original["scale"] = 1.25
        state.write_text(preserved())
        guest("rm " + manifest)
        assert "enrollment_desktop" in cli("--inspect", primary)
        guest("test ! -e " + manifest)
        cli("--adopt", primary)
        cli("--adopt", primary, "--set", "width=1440", failure="Already enrolled")
        actual = json.loads(guest("cat " + manifest))
        assert actual == original, (actual, original)
    assert preserved() == state.read_text()


def drift(prepare):
    files = f"{session} {policy} {sshd}"
    if prepare:
        state.write_text(guest("sha256sum " + files))
        guest(f"""sed -i '1s/{{/{{"tmpfs_size_mib": 384,/' {manifest}
            echo preserved >/tmp/resize-marker""")
        before = guest("findmnt -bn -M /tmp -o SIZE")
        guest(f"""sed -i s/RestartSec=3/RestartSec=7/ {session}
            rm {policy} {sshd}
            rpm -e kcharselect
            {agent} disable --now ssh-agent.socket
            {agent} stop ssh-agent.service""")
        preview = cli("--update", primary, "--check", "--diff")
        assert guest("findmnt -bn -M /tmp -o SIZE") == before
        for token in [
            "RestartSec=7",
            "RestartSec=3",
            policy,
            "+PasswordAuthentication no",
            "Would enable ssh-agent.socket",
        ]:
            assert token in preview, (token, preview)
        guest(f"""grep -qx RestartSec=7 {session}
            test ! -e {policy}
            test ! -e {sshd}
            test "$({agent} is-enabled ssh-agent.socket)" = disabled
            test "$({agent} is-active ssh-agent.socket)" = inactive
            test "$(rpm -q kcharselect --quiet || echo missing)" = missing""")
    else:
        assert guest("sha256sum " + files) == state.read_text()
        assert guest("cat /tmp/resize-marker") == "preserved"
        assert int(guest("findmnt -bn -M /tmp -o SIZE")) == 384 * 1024**2
        guest(
            f"rpm -q kcharselect; {agent} is-active ssh-agent.socket; {agent} is-enabled ssh-agent.socket"
        )
        assert "changed=0" in cli("--update", primary, "--check", "--diff")


def fleet(prepare):
    override = units + "/plasma-kwin_wayland.service.d/headless.conf"
    widths = {"primary": 1440, "second": 1600}
    if prepare:
        for host, width in widths.items():
            guest(
                f"""sed -Ei 's/"width": *[0-9]+/"width": {width}/' {manifest}""", host
            )
        guest(f"""sed -i '1s/{{/{{"tmpfs_size_mib": 0,/' {manifest}""", "second")
        guest(f"rm {manifest} {override}", "unmanaged")
        guest(f"echo '{{}}' > {manifest}; rm {override}", "invalid")
        result = subprocess.run(
            [
                "ansible-playbook",
                "ansible/site.yml",
                "--limit",
                ",".join(names.values()),
                "--tags",
                "krdp",
            ],
            check=False,
            cwd=ROOT,
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
        )
        assert result.returncode and "Unexpected manifest fields" in result.stdout, (
            result.stdout
        )
        inventory = json.loads(
            run(ROOT / "ansible/inventory.py", "--list", capture_output=True).stdout
        )
        live = set(inventory["incus_desktops"]["hosts"])
        assert names["stopped"] not in live
        assert set(names.values()) - {names["stopped"]} <= live
        guest(f"test ! -e {override}; rm {manifest}", "invalid")
    else:
        assert guest("findmnt -bn -M /tmp -o SIZE", "second") == "0"
        assert int(guest("findmnt -bn -M /tmp -o SIZE", "primary")) > 0
    for host, width in widths.items():
        guest(f"grep -F -- '--width {width} ' {override}", host)
    for host in ["unmanaged", "invalid"]:
        guest(f"test ! -e {manifest}; test ! -e {override}", host)
    assert incus("list", names["stopped"], "-c", "s", "--format=csv") == "STOPPED"


def vulkan():
    # A running KRdp process still maps the old libraries until it restarts.
    incus("restart", primary)
    for _ in range(90):
        try:
            guest("""systemctl is-active kpipewire-vulkan-ldconfig.service
                pid=$(pgrep -x krdpserver)
                grep -F /usr/local/lib64/libKPipeWireRecord.so.6 /proc/$pid/maps
                grep -F /usr/local/ffmpeg-git/lib64/libavcodec.so /proc/$pid/maps""")
            return
        except subprocess.CalledProcessError:
            time.sleep(1)
    raise RuntimeError("KRdp did not load the rebuilt libraries after restart")


def desktop():
    cfg = json.loads(guest("cat " + manifest))
    for feature in ["dev_tools", "vscode", "docker"]:
        assert cfg[feature] == (scenario == "default"), (feature, cfg)
    if scenario == "default":
        devices = set(incus("config", "device", "list", primary).splitlines())
        assert {"ssh", "rdp"} <= devices, devices
        assert (
            incus("config", "device", "get", primary, "eth0", "security.acls")
            == primary
        )
        assert incus("config", "get", primary, "limits.cpu") == "4"
        assert incus("config", "get", primary, "limits.memory") == "8GiB"
    else:
        guest(
            "test ! -e /dev/dri/renderD128 && test ! -x /usr/bin/code && test ! -x /usr/bin/docker && test ! -d /home/tester/.nvm"
        )

    guest(f"""{agent} stop ssh-agent.service
        test "$({agent} is-active ssh-agent.service)" = inactive
        su - tester -c 'env -u SSH_AUTH_SOCK bash -ic "printenv SSH_AUTH_SOCK"' | grep /ssh-agent
        su - tester -c 'ssh-add -l' | grep 'no identities'
        {agent} is-active ssh-agent.service""")
    args = (
        ["--skip-limits", "--skip-proxies", "--skip-gpu"]
        if scenario == "minimal"
        else ["--all"]
    )
    credentials = directory / "primary"
    if scenario == "minimal" and "KDE_TEST_SEED" in os.environ:
        credentials = Path(os.environ["KDE_TEST_SEED"])
    run(
        ROOT / "tests/test-integration.sh",
        "--container",
        primary,
        "--user",
        "tester",
        *args,
        env={
            **os.environ,
            "KDE_TEST_KEY": str(credentials / "key"),
            "KDE_TEST_PASSWORD": (credentials / "password").read_text(),
        },
    )


if __name__ == "__main__":
    for key in list(os.environ):
        if key.startswith("ANSIBLE_"):
            del os.environ[key]
    os.environ["ANSIBLE_CONFIG"] = str(ROOT / "ansible.cfg")
    prepare = sys.argv[1] == "prepare"
    if scenario in ("adoption", "drift", "fleet"):
        {"adoption": adoption, "drift": drift, "fleet": fleet}[scenario](prepare)
    elif scenario in ("minimal", "default"):
        desktop()
    elif scenario == "vulkan":
        vulkan()
    if scenario == "default":
        assert json.loads(guest("cat " + manifest))["tmpfs_size_mib"] == 2048
        assert int(guest("findmnt -bn -M /tmp -o SIZE")) == 2 * 1024**3
    elif scenario == "minimal":
        assert "tmpfs_size_mib" not in json.loads(guest("cat " + manifest))
        ram_kib = int(guest("awk '/^MemTotal:/ {print $2}' /proc/meminfo"))
        assert int(guest("findmnt -bn -M /tmp -o SIZE")) == max(1, ram_kib // 8192) * 1024**2
    assert guest("stat -c %u:%a " + manifest) == "0:600"
    guest("test ! -e /etc/dnf/libdnf5.conf.d/99-rpm-cache.conf")
    assert "rpm-cache" not in incus("config", "device", "list", primary)
