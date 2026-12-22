"""Read-only evidence collector, run with the guest's Python."""

import json
import platform
import pwd
import re
import subprocess
from pathlib import Path

if platform.freedesktop_os_release()["ID"] != "fedora":
    raise SystemExit("Expected Fedora")

users = {}
for account in pwd.getpwall():
    if account.pw_dir != "/home/" + account.pw_name or not account.pw_uid:
        continue
    config = Path(account.pw_dir) / ".config"
    units = config / "systemd/user"
    session = units / "plasma-headless-session.service"
    if not session.is_file() or "startplasma-wayland" not in session.read_text():
        continue
    if not (config / "krdpserverrc").is_file():
        continue
    display = {}
    kwin = units / "plasma-kwin_wayland.service.d/headless.conf"
    if kwin.is_file():
        for key, value in re.findall(r"--(width|height)[= ]+(\d+)", kwin.read_text()):
            display[key] = int(value)
    try:
        sections = json.loads((config / "kwinoutputconfig.json").read_text())
        scales = [
            item["scale"]
            for section in sections
            if section["name"] == "outputs"
            for item in section["data"]
            if item.get("connectorName") == "Virtual-0"
        ]
        if len(scales) == 1:
            display["scale"] = scales[0]
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        pass
    users[account.pw_name] = display

rpms = set(
    subprocess.check_output(
        ["rpm", "-qa", "--qf", "%{NAME}\\n"], text=True
    ).splitlines()
)
drivers = {
    "mesa-va-drivers-freeworld",
    "libva-intel-media-driver",
    "intel-media-driver",
    "libva-nvidia-driver",
}
print(
    json.dumps(
        {
            "users": users,
            "vaapi_drivers": sorted(drivers & rpms),
            "timezone": str(Path("/etc/localtime").resolve()).removeprefix(
                "/usr/share/zoneinfo/"
            ),
            "fedora": platform.freedesktop_os_release()["VERSION_ID"],
            "docker": "moby-engine" in rpms,
            "cuda": "cuda-toolkit" in rpms,
            "dev_tools": {"fastfetch", "rust-analyzer", "cmake"} <= rpms,
            "vscode": "code" in rpms,
            "browsers": {"chromium", "firefox"} <= rpms,
            "nonfree_ffmpeg": "ffmpeg" in rpms,
            "antigravity": Path("/opt/antigravity/antigravity").is_file(),
            "kpipewire_vulkan": Path(
                "/usr/local/lib64/libKPipeWireRecord.so.6"
            ).exists(),
        }
    )
)
