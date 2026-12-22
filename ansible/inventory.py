#!/usr/bin/env python3
"""Ansible inventory scoped to the active Incus remote and project."""

import json
import subprocess
import sys


def incus(*args):
    return subprocess.check_output(["incus", *args], text=True).strip()


def inventory(instances, remote, project):
    hosts = {}
    for instance in instances:
        if instance["type"] != "container" or instance["status"] != "Running":
            continue
        name = instance["name"]
        if name in ("all", "ungrouped", "incus_desktops"):
            continue
        config = instance["expanded_config"]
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
            for k, d in instance["expanded_devices"].items()
            if d["type"] in ("gpu", "proxy", "nic", "unix-char") or d.get("path") == "/"
        }

        hosts[name] = {
            "ansible_incus_host": name,
            "incus_nvidia": config.get("nvidia.runtime") == "true",
            "incus_devices": devices,
            "incus_limits": {
                k: v for k, v in config.items() if k.startswith("limits.")
            },
        }
    return {
        "incus_desktops": {
            "hosts": list(hosts),
            "vars": {
                "ansible_connection": "community.general.incus",
                "ansible_incus_remote": remote,
                "ansible_incus_project": project,
            },
        },
        "_meta": {"hostvars": hosts},
    }


if __name__ == "__main__":
    if "--list" in sys.argv:
        print(
            json.dumps(
                inventory(
                    json.loads(incus("list", "--format=json")),
                    incus("remote", "get-default"),
                    incus("project", "get-current"),
                )
            )
        )
    else:
        print("{}")
