#!/usr/bin/env python3
"""Limit the production inventory to this scenario's disposable containers."""

import json
import os
import subprocess
from pathlib import Path

directory = Path(os.environ["MOLECULE_EPHEMERAL_DIRECTORY"]) / "guests"
owned = {p.read_text() for p in directory.glob("*/name")}
script = Path(__file__).resolve().parents[2] / "ansible/inventory.py"
data = json.loads(subprocess.check_output([script, "--list"]))
hosts = data["_meta"]["hostvars"]
data["_meta"]["hostvars"] = {name: hosts[name] for name in owned & hosts.keys()}
data["incus_desktops"]["hosts"] = list(data["_meta"]["hostvars"])
print(json.dumps(data))
