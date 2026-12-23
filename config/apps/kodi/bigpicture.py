# SPDX-License-Identifier: GPL-2.0-only
# Adapted from teeedubb's Steam Launcher 3.7.11 Linux launch and focus logic.
import os
import re
from pathlib import Path
import subprocess
import sys
import tempfile
import time

STEAM = "@steam@"
WMCTRL = "@wmctrl@"
OPENBOX = "@openbox@"


def wm(*args):
    try:
        result = subprocess.run([WMCTRL, *args], capture_output=True, timeout=3)
        return result.stdout.decode(errors="replace") if result.returncode == 0 else ""
    except subprocess.TimeoutExpired:
        return ""


def picture_window():
    for line in wm("-lx").splitlines():
        fields = line.split(None, 4)
        if len(fields) == 5 and "steam" in fields[2].lower() and "big picture" in fields[4].lower():
            return fields[0]
    return None


def running():
    try:
        pid = int((Path.home() / ".steam/steam.pid").read_text().strip())
        return Path(f"/proc/{pid}/comm").read_text().strip() == "steam"
    except (OSError, ValueError):
        return False


def launch(env):
    window = picture_window() if env.get("DISPLAY") else None
    if window:
        wm("-ia", window)
        return None
    args = ["steam://open/bigpicture"] if running() else ["-gamepadui", "steam://open/bigpicture"]
    return subprocess.Popen([STEAM, *args], env=env, start_new_session=True)


def valid(action):
    return bool(re.fullmatch(r"(run|install):[1-9][0-9]{0,9}", action)) and int(action.split(":")[1]) <= 4294967295


def game(action, env):
    if not valid(action):
        raise ValueError("Invalid Steam request")
    verb, key = action.split(":")
    uri = "rungameid" if verb == "run" else "install"
    return subprocess.Popen([STEAM, f"steam://{uri}/{key}"], env=env, start_new_session=True)


def play(action=""):
    process = launch(os.environ.copy())
    deadline = time.monotonic() + 120
    while not (window := picture_window()):
        if process and process.poll() not in (None, 0) and not running():
            return "Steam failed to start. Check your Steam installation."
        if time.monotonic() >= deadline:
            return "Big Picture did not appear. Finish Steam setup or sign in from your desktop."
        time.sleep(1)
    wm("-ia", window)
    if action:
        game(action, os.environ.copy())
    missing = 0
    while missing < 5:
        time.sleep(1)
        missing = 0 if picture_window() else missing + 1
    if process:
        process.poll()
    return ""


def session(command):
    manager = None
    try:
        if not wm("-m"):
            manager = subprocess.Popen([OPENBOX, "--sm-disable"])
            for _ in range(50):
                if wm("-m") or manager.poll() is not None:
                    break
                time.sleep(0.1)
        with tempfile.TemporaryDirectory(dir=os.getenv("XDG_RUNTIME_DIR")) as folder:
            request = Path(folder) / "steam"
            error = ""
            while True:
                env = dict(os.environ, KODI_STEAM_REQUEST=str(request), KODI_AE_SINK="ALSA")
                if error:
                    print(error, file=sys.stderr, flush=True)
                    env["KODI_STEAM_ERROR"] = error
                status = subprocess.call(command, env=env)
                if not request.exists():
                    return status
                action = request.read_text()
                request.unlink()
                try:
                    error = play(action) if action else play()
                except (OSError, ValueError) as exc:
                    error = str(exc)
    finally:
        if manager and manager.poll() is None:
            manager.terminate()
            try:
                manager.wait(timeout=5)
            except subprocess.TimeoutExpired:
                manager.kill()
                manager.wait()


if __name__ == "__main__":
    sys.exit(session(sys.argv[1:]))
