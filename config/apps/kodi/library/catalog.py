# SPDX-License-Identifier: GPL-2.0-only
import json
import os
from pathlib import Path
import re
import tempfile
import time
import urllib.parse
import urllib.request

HOME = Path.home()
CONFIG = HOME / ".config/kodi-steam/account.json"
CACHE = HOME / ".cache/kodi-steam"
ROOTS = [HOME / p for p in (".local/share/Steam", ".steam/steam", ".steam/root",
                            ".var/app/com.valvesoftware.Steam/data/Steam")]


def save(path, data):
    path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(mode="w", dir=path.parent, delete=False) as file:
        json.dump(data, file)
    os.replace(file.name, path)


def read(path):
    try:
        return path.read_text(encoding="utf-8", errors="replace")
    except OSError:
        return ""


def fields(text):
    return {k.lower(): v.replace(r'\\', chr(92)).replace(r'\"', '"')
            for k, v in re.findall(r'"([^"]+)"\s*"((?:\\.|[^"\\])*)"', text)}


def appid(value):
    return bool(re.fullmatch(r"[1-9][0-9]{0,9}", str(value))) and int(value) <= 4294967295


def local_games():
    roots = {p.resolve() for p in ROOTS if p.is_dir()}
    folders = set(roots)
    for root in roots:
        text = read(root / "steamapps/libraryfolders.vdf")
        for raw in re.findall(r'"(?:path|[0-9]+)"\s*"([^"]+)"', text, re.I):
            if raw.startswith("/"):
                folders.add(Path(raw.replace(r'\\', chr(92))))
    games = {}
    for folder in folders:
        for path in (folder / "steamapps").glob("appmanifest_*.acf"):
            data = fields(read(path))
            key, name = data.get("appid", ""), data.get("name", "")
            if not appid(key) or not name or not data.get("stateflags", "").isdigit():
                continue
            if not int(data["stateflags"]) & 4:
                continue
            if key in {"228980", "1070560", "1391110", "1628350"} or re.match(
                    r"^(Proton (?:Experimental|Hotfix|[0-9])|Steam Linux Runtime|Steamworks Common)", name):
                continue
            games[key] = name
    return games, roots


def art(key, roots):
    for root in roots:
        base = root / "appcache/librarycache"
        for file in (base / (key + "_header.jpg"), base / key / "header.jpg"):
            if file.is_file():
                return str(file)
        for file in (base / key).glob("*/header.jpg"):
            return str(file)
    return f"https://cdn.cloudflare.steamstatic.com/steam/apps/{key}/header.jpg"


def owned(account):
    query = urllib.parse.urlencode(dict(key=account["key"], steamid=account["steamid"],
        include_appinfo=1, include_played_free_games=1, format="json"))
    url = "https://api.steampowered.com/IPlayerService/GetOwnedGames/v1/?" + query
    with urllib.request.urlopen(url, timeout=10) as reply:
        response = json.load(reply)["response"]
    if not isinstance(response.get("games"), list) and response.get("game_count") != 0:
        raise ValueError("No library returned")
    return {str(g["appid"]): g["name"] for g in response.get("games", [])
            if appid(g.get("appid")) and g.get("name")}


def catalog(force=False):
    installed, roots = local_games()
    titles = {}
    status = "Installed only"
    if CONFIG.is_file():
        try:
            account = json.loads(read(CONFIG))
            if not re.fullmatch(r"[0-9]{17}", account["steamid"]):
                raise ValueError
            cache = CACHE / (account["steamid"] + ".json")
            try:
                saved = json.loads(read(cache))
                if isinstance(saved, dict):
                    titles = {k: v for k, v in saved.items() if appid(k) and isinstance(v, str)}
            except ValueError:
                pass
            if force or not titles or time.time() - cache.stat().st_mtime > 1800:
                titles = owned(account)
                save(cache, titles)
            status = "Steam library"
        except (ValueError, KeyError, OSError, TypeError):
            status = "Sync unavailable · cached" if titles else "Sync unavailable · installed only"
    titles.update(installed)
    rows = [(key, name, key in installed, art(key, roots))
            for key, name in sorted(titles.items(), key=lambda item: item[1].casefold())]
    return rows, f"{status}  ·  {len(rows)} titles  ·  {len(installed)} installed"


if __name__ == "__main__":
    from getpass import getpass
    steamid = input("SteamID64 (17 digits): ").strip()
    key = getpass("Personal Steam Web API key (hidden): ").strip()
    if not re.fullmatch(r"[0-9]{17}", steamid) or not re.fullmatch("[a-fA-F0-9]{32}", key):
        raise SystemExit("Invalid SteamID64 or key format. Nothing saved.")
    account = dict(steamid=steamid, key=key)
    try:
        games = owned(account)
    except (ValueError, KeyError, OSError, TypeError):
        raise SystemExit("Steam did not return the library. Check the ID, key and network. Nothing saved.")
    save(CONFIG, account)
    save(CACHE / (steamid + ".json"), games)
    print(f"Synced {len(games)} games. Refresh Games in Kodi.")
