"""Map one joydev controller to Kodi's generic gamepad, without grabbing it."""
import fcntl
import hashlib
import os
from pathlib import Path
import select
import shutil
import struct
import sys
import tempfile
import time
import xml.etree.ElementTree as ET

PROFILE = "game.controller.default"
DATA = Path.home() / ".kodi/userdata/addon_data/peripheral.joystick"
EVENT = struct.Struct("=IhBB")


def describe(fd):
    def read(number, size):
        buf = bytearray(size)
        fcntl.ioctl(fd, 0x80006a00 | size << 16 | number, buf)
        return buf
    name = read(0x13, 128).split(b"\0", 1)[0].decode(errors="replace")
    return dict(name=name, provider="linux", buttoncount=str(read(0x12, 1)[0]),
                axiscount=str(read(0x11, 1)[0]))


def read_event(fd):
    data = os.read(fd, EVENT.size)
    if len(data) != EVENT.size:
        raise OSError("Gamepad disconnected")
    _, value, kind, number = EVENT.unpack(data)
    return kind & 0x7f, number, value


def capture(fd, label, neutral, used, optional):
    print(label + (" (Enter to skip)" if optional else ""), flush=True)
    while True:
        ready = select.select([fd, sys.stdin], [], [])[0]
        if sys.stdin in ready:
            if not sys.stdin.readline():
                raise KeyboardInterrupt
            if optional:
                return None
        if fd not in ready:
            continue
        kind, n, value = read_event(fd)
        if kind == 1 and value == 1:
            key = ("button", str(n))
        elif kind == 2 and abs(value - neutral.get(n, 0)) > 20000:
            key = ("axis", ("+" if value > neutral.get(n, 0) else "-") + str(n))
        else:
            continue
        while True:
            k, i, v = read_event(fd)
            if (k, i) == (kind, n) and abs(v - (neutral.get(n, 0) if k == 2 else 0)) < 10000:
                break
        if key in used:
            print("Already assigned. Choose another input.")
            continue
        used.add(key)
        print("  ", *key)
        return dict([key])


def make_map(info, controls):
    root = ET.Element("buttonmap")
    device = ET.SubElement(root, "device", info)
    config = ET.SubElement(device, "configuration")
    ET.SubElement(config, "appearance", id=PROFILE)
    layout = ET.SubElement(device, "controller", id=PROFILE)
    for name, binding in controls.items():
        ET.SubElement(layout, "feature", name=name, **binding)
    ET.indent(root)
    return ET.tostring(root, encoding="utf-8", xml_declaration=True)


def save(folder, info, data):
    folder.mkdir(parents=True, exist_ok=True)
    matches = []
    for file in folder.glob("*.xml"):
        try:
            dev = ET.parse(file).find("device")
        except ET.ParseError:
            continue
        if dev is not None and all(dev.get(k, "0") == v for k, v in info.items()) and dev.get("index", "0") == "0":
            matches.append(file)
    if len(matches) > 1:
        sys.exit("Multiple matching maps. No changes made: " + str(matches))
    tag = hashlib.sha256(repr(info).encode()).hexdigest()[:16]
    target = matches[0] if matches else folder / ("gamepad_" + tag + ".xml")
    if target.is_symlink() or (not matches and target.exists()):
        sys.exit("Unexpected map file. No changes made.")
    if matches:
        backup = target.with_suffix(".xml.bak-" + str(time.time_ns()))
        shutil.copy2(target, backup)
        print("Backup:", backup)
    with tempfile.NamedTemporaryFile(dir=folder, delete=False) as tmp:
        tmp.write(data)
    os.replace(tmp.name, target)
    print("Saved:", target)


def main():
    if os.geteuid() == 0:
        sys.exit("Run as the Kodi user without sudo.")
    settings = DATA / "settings.xml"
    if settings.exists():
        driver = ET.parse(settings).findtext("./setting[@id='driver_linux']", "0")
        if driver.strip() not in ("", "0"):
            sys.exit("Set Joystick Support → Driver to Linux in Kodi, then quit Kodi and retry.")
    devices = []
    for path in sorted(Path("/dev/input").glob("js[0-9]*")):
        try:
            with path.open("rb", buffering=0) as pad:
                info = describe(pad.fileno())
        except OSError as exc:
            print(path, exc)
            continue
        devices.append(path)
        print(len(devices), path, info["name"], info["buttoncount"], "buttons,", info["axiscount"], "axes")
    if not devices:
        sys.exit("No accessible joystick. Connect the controller in D-input mode and close Steam.")
    choice = input("Choose the physical D-input controller by number: ").strip()
    if not choice.isdigit() or not 1 <= int(choice) <= len(devices):
        sys.exit("Cancelled")
    with devices[int(choice)-1].open("rb", buffering=0) as pad:
        fd = pad.fileno()
        info = describe(fd)
        input("Quit Kodi. Release all controls and press Enter to begin. Ctrl+C cancels.")
        neutral = {}
        until = time.monotonic() + 0.35
        while time.monotonic() < until and select.select([fd], [], [], 0.1)[0]:
            kind, n, value = read_event(fd)
            if kind == 2:
                neutral[n] = value
        used, controls = set(), {}
        print("Press and release each control. Leave the rear paddles alone.")
        for name, label, optional in [
            ("up", "D-pad up", False), ("down", "D-pad down", False),
            ("left", "D-pad left", False), ("right", "D-pad right", False),
            ("a", "Select / OK", False), ("b", "Back / Cancel", False),
            ("x", "Context menu", True), ("y", "Full screen", True),
            ("back", "Home", True), ("start", "Player controls", True),
            ("leftbumper", "Scroll up", True), ("rightbumper", "Scroll down", True),
        ]:
            binding = capture(fd, label, neutral, used, optional)
            if binding:
                controls[name] = binding
    if input("Save this Kodi navigation map? [y/N] ").strip().lower() in ("y", "yes"):
        save(DATA / "resources/buttonmaps/xml/linux", info, make_map(info, controls))


if __name__ == "__main__":
    try:
        main()
    except (KeyboardInterrupt, EOFError):
        sys.exit("Cancelled")
    except (OSError, ET.ParseError) as exc:
        sys.exit(str(exc))
