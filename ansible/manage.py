"""Build a single-host Ansible invocation from a guest-owned manifest."""

import argparse
import json
import re
import subprocess
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
MANIFEST = "/etc/incus-kde.json"
FLAGS = [
    "docker",
    "cuda",
    "dev_tools",
    "vscode",
    "browsers",
    "nonfree_ffmpeg",
    "antigravity",
    "kpipewire_vulkan",
    "nvidia",
]
FIELDS = {*FLAGS, "user", "width", "height", "scale", "schema"}
WRITE = """
import os, sys, tempfile
with tempfile.NamedTemporaryFile(dir=os.path.dirname(sys.argv[1])) as f:
    f.write(sys.stdin.buffer.read())
    f.flush()
    try:
        os.link(f.name, sys.argv[1])
    except FileExistsError:
        sys.exit("Already enrolled. Refusing to replace " + sys.argv[1])
"""


def incus(*args, data=None):
    return subprocess.check_output(["incus", *args], input=data, text=True).strip()


def guest(name, *args, data=None):
    return incus("exec", name, "--", *args, data=data)


def validate(cfg):
    if not isinstance(cfg, dict) or set(cfg) != FIELDS:
        raise ValueError("Unexpected manifest fields or missing settings")
    if type(cfg["schema"]) is not int or cfg["schema"] != 1:
        raise ValueError("Unsupported manifest schema")
    if (
        cfg["user"] == "root"
        or not isinstance(cfg["user"], str)
        or not re.fullmatch("[a-z_][a-z0-9_-]{0,31}", cfg["user"])
    ):
        raise ValueError("Invalid user")
    for key in FLAGS:
        if type(cfg[key]) is not bool:
            raise ValueError(f"{key} must be true or false")
    for key in ("width", "height", "scale"):
        types = (int, float) if key == "scale" else (int,)
        if type(cfg[key]) not in types or not 0 < cfg[key] < float("inf"):
            raise ValueError(f"Missing or invalid {key}, supply --set {key}=NUMBER")
    if cfg["width"] < 640 or cfg["height"] < 480:
        raise ValueError("Resolution must be at least 640x480")
    return cfg


def settings(pairs):
    result = {}
    for pair in pairs:
        key, sep, value = pair.partition("=")
        if not sep or key not in FIELDS - {"schema"}:
            raise ValueError(f"Invalid setting {key}")
        result[key] = value if key == "user" else json.loads(value)
    return result


def infer(evidence, overrides):
    users = evidence["users"]
    user = overrides.get("user") or (next(iter(users)) if len(users) == 1 else None)
    if user not in users:
        raise ValueError(f"Select --set user=NAME from desktop accounts {list(users)}")
    display = {key: users[user].get(key) for key in ("width", "height", "scale")}
    return validate(
        {
            "schema": 1,
            "user": user,
            **display,
            **{key: evidence[key] for key in FLAGS},
            **overrides,
        }
    )


def inspect_guest(name, overrides):
    info = next(
        (
            i
            for i in json.loads(incus("list", name, "--format=json"))
            if i["name"] == name and i["type"] == "container"
        ),
        None,
    )
    if not info or info["status"] != "Running":
        raise ValueError(f"Expected a running container named {name}")
    evidence = json.loads(
        guest(name, "python3", "-", data=(HERE / "probe.py").read_text())
    )
    config = info["expanded_config"]
    evidence["nvidia"] = config.get("nvidia.runtime") == "true"
    devices = {
        k: {
            p: v
            for p, v in d.items()
            if p
            in (
                "type",
                "listen",
                "connect",
                "size",
                "pci",
                "id",
                "vendorid",
                "security.acls",
            )
        }
        for k, d in info["expanded_devices"].items()
        if d["type"] in ("gpu", "proxy", "nic", "unix-char") or d.get("path") == "/"
    }
    print(
        json.dumps(
            {
                "devices": devices,
                "limits": {k: v for k, v in config.items() if k.startswith("limits.")},
                "observed": evidence,
            },
            indent=2,
        )
    )
    return infer(evidence, overrides)


def play(name, cfg, args):
    account = guest(name, "getent", "passwd", cfg["user"]).split(":")
    if len(account) != 7 or account[2] == "0" or account[5] != "/home/" + cfg["user"]:
        raise ValueError("Unexpected desktop home")
    variables = {
        "desktop": cfg,
        "initializing": bool(args.initialize),
        "ansible_connection": "community.general.incus",
        "ansible_incus_host": name,
        "ansible_incus_remote": incus("remote", "get-default"),
        "ansible_incus_project": incus("project", "get-current"),
    }
    cmd = [
        "ansible-playbook",
        "-i",
        name + ",",
        str(HERE / "site.yml"),
        "-e",
        json.dumps(variables),
    ]
    if args.check:
        cmd.append("--check")
    if args.diff:
        cmd.append("--diff")
    if args.initialize:
        cmd.extend(["--tags", "krdp,ssh,docker,policy,environment"])
    elif args.tags:
        cmd.extend(["--tags", args.tags])
    subprocess.run(cmd, check=True, cwd=HERE)


def process(name, args):
    if not re.fullmatch("[A-Za-z0-9][A-Za-z0-9-]*", name) or name in (
        "all",
        "ungrouped",
    ):
        raise ValueError("Expected a simple Incus instance name")
    print(f"== {name} ==", flush=True)
    if args.update or args.update_all:
        state = guest(
            name,
            "sh",
            "-ec",
            f"if test -e {MANIFEST}; then cat {MANIFEST}; else echo absent; fi",
        )
        if state == "absent":
            if args.update_all:
                print("Skipped unmanaged guest")
                return
            raise ValueError("Unmanaged guest. Run --inspect and --adopt first")
        play(name, validate(json.loads(state)), args)
        return
    overrides = settings(args.set)
    if args.initialize or args.record:
        cfg = validate(dict(schema=1, **overrides))
        if args.initialize:
            play(name, cfg, args)
            return
    else:
        cfg = inspect_guest(name, overrides)
        print("Proposed configuration (current state, not original flags)")
        print(json.dumps(cfg, indent=2))
    if args.record or args.adopt:
        guest(
            name,
            "python3",
            "-c",
            WRITE,
            MANIFEST,
            data=json.dumps(cfg, indent=2) + "\n",
        )
        print(f"Created {MANIFEST}")


def main():
    parser = argparse.ArgumentParser()
    modes = parser.add_mutually_exclusive_group(required=True)
    for mode in ("inspect", "adopt", "update", "initialize", "record"):
        modes.add_argument("--" + mode, metavar="NAME")
    modes.add_argument("--update-all", action="store_true")
    parser.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--diff", action="store_true")
    parser.add_argument("--tags")
    args = parser.parse_args()
    allowed = {"ssh", "docker", "policy", "environment", "packages", "krdp", "upgrade"}
    if args.tags is not None and not set(args.tags.split(",")) <= allowed:
        parser.error("Choose comma-separated tags from " + ", ".join(sorted(allowed)))
    if args.update or args.update_all:
        if args.set:
            parser.error("--set is only for onboarding")
    elif args.check or args.diff or args.tags:
        parser.error("--check, --diff and --tags require update mode")
    if args.update_all:
        names = []
        for item in json.loads(incus("list", "--format=json")):
            if item["type"] != "container":
                continue
            if item["status"] == "Running":
                names.append(item["name"])
            else:
                print("Skipped", item["name"], item["status"])
    else:
        names = [
            args.inspect or args.adopt or args.update or args.initialize or args.record
        ]
    failed = False
    for name in names:
        try:
            process(name, args)
        except (ValueError, OSError, subprocess.CalledProcessError) as exc:
            print(f"{name}: {exc}", file=sys.stderr)
            failed = True
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
