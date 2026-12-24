"""Strict conversion of guest data. Never merge guest keys into play variables."""

import re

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


def validate(cfg):
    if not isinstance(cfg, dict) or set(cfg) - {"tmpfs_size_mib"} != FIELDS:
        raise ValueError("Unexpected manifest fields or missing settings")
    if (
        not isinstance(cfg["schema"], int)
        or isinstance(cfg["schema"], bool)
        or cfg["schema"] != 1
    ):
        raise ValueError("Unsupported manifest schema")
    if (
        cfg["user"] == "root"
        or not isinstance(cfg["user"], str)
        or not re.fullmatch("[a-z_][a-z0-9_-]{0,31}", cfg["user"])
    ):
        raise ValueError("Invalid user")
    if "tmpfs_size_mib" in cfg:
        size = cfg["tmpfs_size_mib"]
        if isinstance(size, bool) or not isinstance(size, int) or size < 0:
            raise ValueError("tmpfs_size_mib must be a nonnegative integer (0 means unlimited)")
    for key in FLAGS:
        if type(cfg[key]) is not bool:
            raise ValueError(f"{key} must be true or false")
    for key in ("width", "height", "scale"):
        types = (int, float) if key == "scale" else (int,)
        if (
            isinstance(cfg[key], bool)
            or not isinstance(cfg[key], types)
            or not 0 < cfg[key] < float("inf")
        ):
            raise ValueError(f"Missing or invalid {key}, supply --set {key}=NUMBER")
    if cfg["width"] < 640 or cfg["height"] < 480:
        raise ValueError("Resolution must be at least 640x480")
    return cfg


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


class FilterModule:
    def filters(self):
        return {"desktop_validate": validate, "desktop_infer": infer}
