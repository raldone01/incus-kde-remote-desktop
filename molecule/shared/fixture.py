"""Incus lifecycle for Molecule. Only operate on names allocated by this run."""

import json
import os
import secrets
import socket
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]


def run(*args, **kwargs):
    return subprocess.run(args, cwd=ROOT, check=True, **kwargs)


def incus(*args):
    return run("incus", *args, stdout=subprocess.PIPE, text=True).stdout.strip()


def allocate(directory):
    directory.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = "kde-test-" + secrets.token_hex(8)
    if json.loads(incus("list", name, "--format=json")):
        raise RuntimeError(f"Instance already exists: {name}")
    (directory / "name").write_text(name)
    return name


def provision(directory, full=False):
    name = allocate(directory)
    key = directory / "key"
    run("ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key)
    password = secrets.token_urlsafe(24)
    (directory / "password").write_text(password)
    args = [
        "-n",
        name,
        "-u",
        "tester",
        "-k",
        str(key) + ".pub",
        "-s",
        "1.5",
        "--tmpfs-size",
        "2GiB" if full else "auto",
        "--no-workaround-kpipewire-vulkan",
    ]
    if full:
        with socket.socket() as ssh, socket.socket() as rdp:
            ssh.bind(("127.0.0.1", 0))
            rdp.bind(("127.0.0.1", 0))
            args.extend(
                [
                    "-l",
                    "127.0.0.1",
                    "--proxy-ssh-host-port",
                    str(ssh.getsockname()[1]),
                    "--proxy-rdp-host-port",
                    str(rdp.getsockname()[1]),
                ]
            )
        args.extend(
            [
                "--cpu",
                "4",
                "--memory",
                "8GiB",
                "--storage",
                "40GiB",
                "--memlock",
                "64MiB",
                "--egress-only",
            ]
        )
    else:
        args.extend(
            ["--no-dev-tools", "--no-vscode", "--no-docker", "--no-gpu", "--no-vaapi"]
        )
    if os.getenv("KDE_TEST_RPM_CACHE"):
        args.extend(["--rpm-cache-dir", os.environ["KDE_TEST_RPM_CACHE"]])
    run(
        ROOT / "setup-fedora-kde-rdp.sh",
        *args,
        env={**os.environ, "USER_PASSWORD": password, "EGRESS_ONLY_ACL_NAME": name},
    )
    # Check the live first boot before a clone or a later RDP connection can
    # change the display. The manifest alone only shows the requested value.
    outputs = json.loads(
        incus(
            "exec",
            name,
            "--",
            "systemd-run",
            "--quiet",
            "--user",
            "-M",
            "tester@",
            "--pipe",
            "--wait",
            "--collect",
            "-E",
            "QT_QPA_PLATFORM=wayland",
            "kscreen-doctor",
            "-j",
        )
    )["outputs"]
    assert any(o["name"] == "Virtual-0" and o["scale"] == 1.5 for o in outputs), outputs
    return name


def clone(directory, source, start=True):
    name = allocate(directory)
    incus("copy", source, name, "--instance-only")
    if start:
        incus("start", name)
        for _ in range(90):
            if (
                subprocess.run(
                    [
                        "incus",
                        "exec",
                        name,
                        "--",
                        "systemctl",
                        "--user",
                        "-M",
                        "tester@",
                        "is-active",
                        "--quiet",
                        "app-org.kde.krdpserver.service",
                    ],
                    check=False,
                    capture_output=True,
                ).returncode
                == 0
            ):
                break
            time.sleep(1)
        else:
            raise TimeoutError(f"{name} did not start KRdp")
    return name


def destroy(directory):
    import re
    import shutil

    for path in directory.glob("*/name"):
        name = path.read_text()
        if not re.fullmatch("kde-test-[a-f0-9]{16}", name):
            raise ValueError(name)
        if name in incus("list", "--format=csv", "-c", "n").splitlines():
            incus("delete", "-f", name)
        if name in {
            a["name"]
            for a in json.loads(incus("network", "acl", "list", "--format=json"))
        }:
            incus("network", "acl", "delete", name)
        shutil.rmtree(path.parent)


def create(directory, scenario):
    primary = directory / "primary"
    if scenario == "default":
        provision(primary, True)
        return
    if "KDE_TEST_SEED" in os.environ:
        source = (Path(os.environ["KDE_TEST_SEED"]) / "name").read_text()
        clone(primary, source)
    else:
        source = provision(primary)
    if scenario == "fleet":
        for sibling in ["second", "unmanaged", "invalid", "stopped"]:
            clone(directory / sibling, source, sibling != "stopped")


if __name__ == "__main__":
    os.umask(0o077)
    for key in list(os.environ):
        if key.startswith("ANSIBLE_"):
            del os.environ[key]
    os.environ["ANSIBLE_CONFIG"] = str(ROOT / "ansible.cfg")
    if sys.argv[1] == "seed":
        incus("stop", provision(Path(sys.argv[2]) / "primary"))
    elif sys.argv[1] == "cleanup":
        destroy(Path(sys.argv[2]))
    else:
        directory = Path(os.environ["MOLECULE_EPHEMERAL_DIRECTORY"]) / "guests"
        if sys.argv[1] == "create":
            create(directory, os.environ["MOLECULE_SCENARIO_NAME"])
        else:
            destroy(directory)
