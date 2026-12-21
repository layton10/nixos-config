import json
import os
from pathlib import Path
import re
import subprocess
import sys

home = Path.home()
env = os.environ
data = Path(env.get("XDG_DATA_HOME") or home / ".local/share")
shares = [data, *map(Path, filter(None, env.get("XDG_DATA_DIRS", "").split(":"))),
          home / ".nix-profile/share", Path("/etc/profiles/per-user") / env.get("USER", "") / "share",
          Path("/run/current-system/sw/share"), Path("/usr/local/share"), Path("/usr/share")]
schema = "org.gnome.desktop.interface"


def run(*args):
    result = subprocess.run(args, capture_output=True, text=True, timeout=30,
                            env=dict(env, LC_ALL="C.UTF-8", NO_COLOR="1"))
    if result.returncode:
        raise RuntimeError((result.stderr or result.stdout).strip() or args[0] + " failed")
    return result.stdout.strip()


def game(path):
    active = False
    try:
        for line in Path(path).read_text(errors="replace").splitlines():
            line = line.strip()
            if line.startswith("["):
                active = line == "[Desktop Entry]"
            elif active and not line.startswith("#") and "game" in line.casefold():
                return True
    except OSError:
        pass
    return False


def icon_files():
    # Index loose application icons once per catalog update, including Nix profiles.
    files = {}
    for root in dict.fromkeys([home / ".icons", *(s / "icons" for s in shares)]):
        dirs = [root / "hicolor" / size / "apps" for size in
                ("scalable", "64x64", "128x128", "48x48", "256x256", "96x96", "512x512", "32x32")]
        for directory in [*dirs, root.parent / "pixmaps", root]:
            try:
                for file in directory.iterdir():
                    if file.suffix.lower() in (".svg", ".png", ".xpm") and file.is_file():
                        files.setdefault(file.stem.casefold(), file.as_uri())
            except OSError:
                continue
    return files


def icon_info(raw, desktop_id, files):
    if raw.startswith("/") and Path(raw).is_file():
        return dict(iconNames=[], iconFile=Path(raw).as_uri())
    name = re.sub(r"\.(svg|png|xpm)$", "", Path(raw).name, flags=re.I)
    app_id = desktop_id.removesuffix(".desktop")
    names = list(dict.fromkeys(filter(None, (name, name.lower(), app_id, app_id.lower()))))
    local = next((files[n.casefold()] for n in names if n.casefold() in files), "")
    if name.lower() == "printer" and not local:
        names.extend(["printer-symbolic", "preferences-devices-printer"])
    return dict(iconNames=names, iconFile=local)


def watch():
    from gi.repository import Gio, GLib
    monitor = Gio.AppInfoMonitor.get()
    pending = None
    previous = None

    def update(fresh=False):
        nonlocal pending, previous
        pending = None
        try:
            if fresh:
                # A new GIO context catches even missed directory notifications.
                result = subprocess.check_output(
                    [sys.executable, __file__, "Apps"], text=True, timeout=20
                ).strip()
            else:
                result = json.dumps(dict(page="Apps", error="", items=apps()))
            if result != previous:
                print(result, flush=True)
                previous = result
        except Exception as exc:
            print(json.dumps(dict(page="Apps", error=str(exc))), flush=True)
            previous = None
        return False

    def changed(*_):
        nonlocal pending
        if pending is None:
            pending = GLib.timeout_add(250, update)

    # Profile symlink swaps can bypass GIO directory notifications on NixOS.
    def signature():
        stamp = []
        for base in dict.fromkeys(shares):
            try:
                info = (base / "applications").stat()
                stamp.append((info.st_dev, info.st_ino, info.st_mtime_ns))
            except OSError:
                stamp.append(None)
        return stamp

    last = signature()

    def check_profiles():
        nonlocal last
        current = signature()
        if current != last:
            last = current
            if pending is not None:
                GLib.source_remove(pending)
            update(fresh=True)
        return True

    GLib.timeout_add_seconds(15, check_profiles)
    monitor.connect("changed", changed)
    update()
    GLib.MainLoop().run()


def apps():
    from gi.repository import Gio
    files = icon_files()
    items = []
    for app in Gio.AppInfo.get_all():
        if not app.should_show() or not isinstance(app, Gio.DesktopAppInfo):
            continue
        path = app.get_filename()
        if path:
            items.append(dict(title=app.get_display_name(), id=app.get_id(),
                              game=game(path), **icon_info(app.get_string("Icon") or "", app.get_id(), files),
                              keywords=" ".join(app.get_keywords() or [])))
    return sorted(items, key=lambda a: a["title"].casefold())


def themes():
    current = run("gsettings", "get", schema, "gtk-theme").strip("'")
    names = {"Adwaita", "Adwaita-dark", current}
    for base in dict.fromkeys([home / ".themes", *(d / "themes" for d in shares)]):
        try:
            for folder in base.iterdir():
                if (folder / "gtk-3.0/gtk.css").is_file() or (folder / "gtk-4.0/gtk.css").is_file():
                    names.add(folder.name)
        except OSError:
            continue
    return [dict(title=name, active=name == current, action=["theme", name])
            for name in sorted(names, key=str.casefold)]


def network():
    enabled = run("nmcli", "radio", "wifi") == "enabled"
    items = [dict(title="Wi-Fi", active=enabled, button="Turn off" if enabled else "Turn on",
                  action=["wifi", "off" if enabled else "on"])]
    for line in run("nmcli", "-t", "-e", "no", "-f", "DEVICE,STATE,CONNECTION", "device").splitlines():
        device, state, connection = line.split(":", 2)
        if state == "connected":
            items.append(dict(title=connection, detail=device, active=True,
                              button="Disconnect", action=["disconnect", device]))
    if enabled:
        seen = set()
        for line in run("nmcli", "-t", "-e", "no", "-f", "IN-USE,SIGNAL,SECURITY,SSID",
                        "device", "wifi", "list").splitlines():
            used, signal, security, name = line.split(":", 3)
            if not name or name in seen:
                continue
            seen.add(name)
            if used != "*":
                items.append(dict(title=name, detail=signal + "%  " + (security or "Open"),
                                  button="Connect", action=["connect", name]))
    return items


def bluetooth():
    powered = "Powered: yes" in run("bluetoothctl", "show")
    items = [dict(title="Bluetooth", active=powered, button="Turn off" if powered else "Turn on",
                  action=["power", "off" if powered else "on"])]
    if powered:
        connected = run("bluetoothctl", "devices", "Connected")
        for line in run("bluetoothctl", "devices", "Paired").splitlines():
            if line.startswith("Device "):
                _, addr, name = line.split(" ", 2)
                on = addr in connected
                label = "Disconnect" if on else "Connect"
                items.append(dict(title=name, active=on, button=label,
                                  action=["bt", label.lower(), addr]))
    return items


def audio():
    items = []
    for kind, label in [("sink", "Output"), ("source", "Input")]:
        default = run("pactl", "get-default-" + kind)
        for device in json.loads(run("pactl", "-f", "json", "list", kind + "s")):
            name = device["name"]
            if name.endswith(".monitor"):
                continue
            volume = next(iter(device["volume"].values()))["value_percent"]
            items.append(dict(title=device["description"], detail=label, active=name == default,
                              action=["default", kind, name], volume=int(volume.rstrip("%")),
                              muted=device["mute"]))
    return items


pages = {"Network": network, "Theme": themes, "Bluetooth": bluetooth, "Audio": audio}


def change(op, *args):
    if op == "theme":
        run("gsettings", "set", schema, "gtk-theme", repr(args[0]))
        try:
            run("nwg-look", "-x")
        except Exception as exc:
            raise RuntimeError("GTK setting changed. Export failed — " + str(exc))
    elif op == "bt":
        run("bluetoothctl", "--timeout", "15", *args)
    elif op == "power":
        run("bluetoothctl", "power", *args)
    elif op == "wifi":
        run("nmcli", "radio", "wifi", *args)
    elif op == "disconnect":
        run("nmcli", "device", "disconnect", *args)
    elif op == "connect":
        run("nmcli", "-w", "22", "device", "wifi", "connect", *args)
    elif op == "default":
        run("pactl", "set-default-" + args[0], args[1])
    elif op in ("volume", "mute"):
        run("pactl", "set-" + args[0] + "-" + op, *args[1:])
    elif op == "Log out":
        run("loginctl", "terminate-session", env.get("XDG_SESSION_ID") or "self")
    elif op in ("Shut down", "Reboot"):
        run("systemctl", "poweroff" if op == "Shut down" else "reboot")
    else:
        raise ValueError("Unknown operation")


wallpaper_file = home / ".config/system/wallpaper"
folder_file = home / ".cache/wallpaper/.quicklauncher-folders.json"
defaults = {"Images": "~/pictures/wallpapers", "Live": "~/videos/live-wallpapers"}
extensions = {
    "Images": ".jpg .jpeg .png .webp .bmp .avif .jxl .tif .tiff .heic".split(),
    "Live": ".mp4 .mkv .webm .mov .avi .gif .m4v .mpg .mpeg .wmv .ogv".split(),
}


def wallpapers(result, *action):
    folders = defaults.copy()
    if folder_file.is_file():
        folders.update(json.loads(folder_file.read_text()))
    result["folders"] = folders
    if action and action[0] == "folder":
        _, kind, value = action
        value = value.strip()
        if value:
            directory = Path(value).expanduser()
            if not directory.is_absolute() or not directory.is_dir():
                raise ValueError("Enter an existing absolute path or a path starting with ~/.")
            if not os.access(directory, os.R_OK | os.X_OK):
                raise ValueError("Cannot read this directory.")
        updated = dict(folders, **{kind: value or defaults[kind]})
        folder_file.parent.mkdir(parents=True, exist_ok=True)
        temp = folder_file.with_suffix(".tmp")
        temp.write_text(json.dumps(updated))
        temp.replace(folder_file)
        result["folders"] = folders = updated
        result["saved"] = kind
    elif action:
        _, filename = action
        path = Path(filename)
        if not path.is_file() or not os.access(path, os.R_OK) or "\n" in filename:
            raise ValueError("Cannot use this wallpaper. Check the file and refresh.")
        wallpaper_file.parent.mkdir(parents=True, exist_ok=True)
        # Keep the inode watched by the wallpaper service.
        wallpaper_file.write_text(filename + "\n")

    current = wallpaper_file.read_text().rstrip("\n") if wallpaper_file.exists() else ""
    items = []
    messages = []
    for kind in defaults:
        directory = Path(folders[kind]).expanduser()
        try:
            files = sorted((p for p in directory.iterdir() if not p.name.startswith(".")
                            and p.suffix.lower() in extensions[kind] and p.is_file()),
                           key=lambda p: p.name.casefold())
        except OSError:
            messages.append(kind + " folder unavailable.")
            continue
        for path in files:
            active = str(path) == current
            items.append(dict(title=path.name, detail=kind, active=active,
                              button="" if active else "Apply", action=["wallpaper", str(path)],
                              preview=path.as_uri() if kind == "Images" else ""))
    result["items"] = items
    result["error"] = " ".join(messages)


def main(page, *action):
    if page == "launch":
        from gi.repository import Gio
        app = Gio.DesktopAppInfo.new(action[0])
        if not app or not app.launch([], None):
            raise RuntimeError("Unable to launch " + action[0])
        return
    result = dict(page=page, error="")
    try:
        if page == "Wallpaper":
            wallpapers(result, *action)
        else:
            if action:
                change(*action)
            result["items"] = apps() if page == "Apps" else pages[page]() if page in pages else []
    except Exception as exc:
        result["error"] = str(exc)
    print(json.dumps(result), flush=True)


if __name__ == "__main__":
    if sys.argv[1:] == ["watch"]:
        watch()
    else:
        main(*sys.argv[1:])
