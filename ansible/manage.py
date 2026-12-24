"""Translate the original maintenance flags into a single Ansible invocation."""

import argparse
import json
import os
import re
from pathlib import Path


def settings(pairs):
    result = {}
    for pair in pairs:
        key, sep, value = pair.partition("=")
        if not sep or key == "schema":
            raise ValueError(f"Invalid setting {key}")
        result[key] = value if key == "user" else json.loads(value)
    return result


def command(argv=None):
    parser = argparse.ArgumentParser(allow_abbrev=False)
    modes = parser.add_mutually_exclusive_group(required=True)
    for mode in ("inspect", "adopt", "update"):
        modes.add_argument("--" + mode, metavar="NAME")
    modes.add_argument("--update-all", action="store_true")
    parser.add_argument("--set", action="append", default=[], metavar="KEY=VALUE")
    parser.add_argument("--check", action="store_true")
    parser.add_argument("--diff", action="store_true")
    parser.add_argument("--tags")
    args = parser.parse_args(argv)
    name = args.inspect or args.adopt or args.update
    if not args.update_all and (
        not name
        or not re.fullmatch("[A-Za-z0-9][A-Za-z0-9-]*", name)
        or name in ("all", "ungrouped", "incus_desktops")
    ):
        parser.error("Expected one Incus instance name")
    allowed = {
        "all",
        "ssh",
        "ssh_agent",
        "docker",
        "policy",
        "environment",
        "packages",
        "tmpfs",
        "krdp",
        "upgrade",
        "vulkan",
    }
    if args.tags is not None and not set(args.tags.split(",")) <= allowed:
        parser.error("Choose comma-separated tags from " + ", ".join(sorted(allowed)))
    base = Path(__file__).resolve().parent
    cmd = ["ansible-playbook", "-i", str(base / "inventory.py")]
    if name:
        cmd.extend(["--limit", name])
    if args.update or args.update_all:
        if args.set:
            parser.error("--set is only for onboarding")
        cmd.append(str(base / "site.yml"))
        if args.update:
            cmd.extend(["-e", '{"require_enrollment": true}'])
        if args.check:
            cmd.append("--check")
        if args.diff:
            cmd.append("--diff")
        if args.tags:
            cmd.extend(["--tags", args.tags])
    else:
        if args.check or args.diff or args.tags:
            parser.error("--check, --diff and --tags require update mode")
        try:
            overrides = settings(args.set)
        except ValueError as exc:
            parser.error(str(exc))
        cmd.extend(
            [
                str(base / "adopt.yml"),
                "-e",
                json.dumps(
                    {"enroll": bool(args.adopt), "desktop_overrides": overrides}
                ),
            ]
        )
    return cmd


if __name__ == "__main__":
    try:
        os.execvp("ansible-playbook", command())
    except FileNotFoundError:
        raise SystemExit(
            "Install Ansible and the community.general collection first."
        ) from None
