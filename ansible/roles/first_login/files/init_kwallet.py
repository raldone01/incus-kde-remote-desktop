import hashlib
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import time

PBKDF2_ITERATIONS = 50000
PBKDF2_KEYSIZE = 56
SALT_SIZE = 56


def find_kwallet_daemon():
    for path in ("/usr/bin/ksecretd", "/usr/bin/kwalletd6"):
        if os.path.isfile(path) and os.access(path, os.X_OK):
            return path
    raise RuntimeError("Neither /usr/bin/ksecretd nor /usr/bin/kwalletd6 is installed")


def check_wallet_unlocked(daemon, env):
    try:
        if os.path.basename(daemon) == "ksecretd":
            # Secret Service API provided by ksecretd (KF6 >= 6.14 / Fedora 45+)
            res = subprocess.run(
                [
                    "busctl",
                    "--user",
                    "--auto-start=false",
                    "get-property",
                    "org.freedesktop.secrets",
                    "/org/freedesktop/secrets/aliases/default",
                    "org.freedesktop.Secret.Collection",
                    "Locked",
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            if res.returncode == 0:
                out = res.stdout.strip()
                if out == "b false":
                    return True
                if out == "b true":
                    return False
        else:
            # Legacy kwalletd6 D-Bus interface (older Plasma 6 releases)
            res2 = subprocess.run(
                [
                    "busctl",
                    "--user",
                    "--auto-start=false",
                    "call",
                    "org.kde.kwalletd6",
                    "/modules/kwalletd6",
                    "org.kde.KWallet",
                    "isOpen",
                    "s",
                    "kdewallet",
                ],
                env=env,
                capture_output=True,
                text=True,
                timeout=5,
            )
            if res2.returncode == 0:
                out2 = res2.stdout.strip()
                if out2 == "b true":
                    return True
                if out2 == "b false":
                    return False
    except subprocess.TimeoutExpired:
        return None

    return None


def main():
    password = sys.stdin.buffer.read()
    if not password:
        raise RuntimeError("Empty password provided on stdin for KWallet initialization")

    daemon = find_kwallet_daemon()
    home = os.environ["HOME"]
    config_dir = os.environ.get("XDG_CONFIG_HOME") or os.path.join(home, ".config")
    data_dir = os.environ.get("XDG_DATA_HOME") or os.path.join(home, ".local", "share")
    kwallet_dir = os.path.join(data_dir, "kwalletd")

    os.makedirs(config_dir, mode=0o700, exist_ok=True)
    os.makedirs(kwallet_dir, mode=0o700, exist_ok=True)
    os.chmod(kwallet_dir, 0o700)

    kwalletrc_path = os.path.join(config_dir, "kwalletrc")
    if not os.path.exists(kwalletrc_path):
        with open(kwalletrc_path, "w", encoding="utf-8") as f:
            f.write("[Wallet]\nDefault Wallet=kdewallet\nEnabled=true\nFirst Use=false\n")
        os.chmod(kwalletrc_path, 0o600)

    salt_path = os.path.join(kwallet_dir, "kdewallet.salt")
    kwl_path = os.path.join(kwallet_dir, "kdewallet.kwl")

    if os.path.isfile(kwl_path) and os.path.isfile(salt_path) and os.path.getsize(salt_path) == SALT_SIZE:
        with open(salt_path, "rb") as f:
            salt = f.read()
    else:
        salt = os.urandom(SALT_SIZE)
        with open(salt_path, "wb") as f:
            f.write(salt)
        os.chmod(salt_path, 0o600)

    key = hashlib.pbkdf2_hmac("sha512", password, salt, PBKDF2_ITERATIONS, dklen=PBKDF2_KEYSIZE)

    tmp_sock_dir = tempfile.mkdtemp(prefix="kwallet-init-")
    proc = None
    try:
        os.chmod(tmp_sock_dir, 0o700)
        sock_path = os.path.join(tmp_sock_dir, "kwallet.sock")

        env = {
            "HOME": home,
            "USER": os.environ.get("USER", ""),
            "PATH": os.environ.get("PATH", "/usr/local/bin:/usr/bin:/bin"),
            "LANG": os.environ.get("LANG", "C.UTF-8"),
            "XDG_CONFIG_HOME": config_dir,
            "XDG_DATA_HOME": data_dir,
            "XDG_RUNTIME_DIR": os.environ.get("XDG_RUNTIME_DIR", tmp_sock_dir),
            "QT_QPA_PLATFORM": "offscreen",
            "PAM_KWALLET5_LOGIN": sock_path,
        }
        if "DBUS_SESSION_BUS_ADDRESS" in os.environ:
            env["DBUS_SESSION_BUS_ADDRESS"] = os.environ["DBUS_SESSION_BUS_ADDRESS"]

        r_fd, w_fd = os.pipe()
        os.set_inheritable(r_fd, True)
        srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        srv.bind(sock_path)
        os.chmod(sock_path, 0o600)
        srv.listen(5)
        os.set_inheritable(srv.fileno(), True)

        os.write(w_fd, key)
        os.close(w_fd)

        proc = subprocess.Popen(
            [daemon, "--pam-login", str(r_fd), str(srv.fileno())],
            pass_fds=(r_fd, srv.fileno()),
            env=env,
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            text=True,
        )
        os.close(r_fd)
        srv.close()

        cli = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
        cli.connect(sock_path)
        cli.sendall("".join(f"{k}={v}\n" for k, v in env.items()).encode("utf-8"))
        cli.close()

        deadline = time.monotonic() + 15.0
        unlocked = None
        while time.monotonic() < deadline:
            if proc.poll() is not None:
                _, err_out = proc.communicate(timeout=3)
                raise RuntimeError(f"{daemon} exited early (rc={proc.returncode}): {err_out.strip()}")
            state = check_wallet_unlocked(daemon, env)
            if state is True and os.path.isfile(kwl_path) and os.path.getsize(kwl_path) > 0:
                unlocked = True
                break
            if state is False:
                unlocked = False
                break
            time.sleep(0.1)

        if unlocked is False:
            raise RuntimeError("KWallet did not unlock with the supplied password")
        if unlocked is not True:
            raise RuntimeError("Timed out waiting for KWallet initialization over D-Bus")
    finally:
        if proc is not None and proc.poll() is None:
            proc.terminate()
            try:
                proc.wait(timeout=5)
            except subprocess.TimeoutExpired:
                proc.kill()
                proc.wait(timeout=3)
        shutil.rmtree(tmp_sock_dir, ignore_errors=True)

    if not os.path.isfile(kwl_path) or os.path.getsize(kwl_path) == 0:
        raise RuntimeError(f"Expected non-empty KWallet file at {kwl_path}")
    os.chmod(kwl_path, 0o600)
    os.chmod(salt_path, 0o600)


if __name__ == "__main__":
    main()
