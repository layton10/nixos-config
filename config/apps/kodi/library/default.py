# SPDX-License-Identifier: GPL-2.0-only
import sys
from urllib.parse import quote, parse_qs

import xbmc
import xbmcgui
import xbmcplugin
from catalog import catalog, appid, local_games

handle = int(sys.argv[1])
game = parse_qs(sys.argv[2].lstrip("?")).get("game", [""])[0]
if appid(game):
    action = "run" if game in local_games()[0] else "install"
    xbmc.executebuiltin(f"RunScript(script.nixos.steam,{action},{game})")
    if handle >= 0:
        xbmcplugin.setResolvedUrl(handle, False, xbmcgui.ListItem())
    sys.exit()
home = xbmcgui.Window(10000)
version = parse_qs(sys.argv[2].lstrip("?")).get("v", [""])[0]
refresh = bool(version and version != home.getProperty("SteamLastSync"))
home.setProperty("SteamStatus", "Reading Steam library…")
rows, status = catalog(refresh)
items = []
for key, title, installed, artwork in rows:
    action = "run" if installed else "install"
    target = "favourites://" + quote(f"RunScript(script.nixos.steam,{action},{key})", safe="")
    item = xbmcgui.ListItem(label=title, offscreen=True)
    item.setArt({"thumb": artwork, "icon": "DefaultGames.png"})
    item.setProperty("node.target_url", target)
    item.setProperty("InstallState", "Play" if installed else "Install")
    items.append((f"plugin://plugin.program.steamlibrary/?game={key}", item, False))
if items:
    xbmcplugin.addDirectoryItems(handle, items, len(items))
home.setProperty("SteamLastSync", version)
home.setProperty("SteamStatus", status)
xbmcplugin.endOfDirectory(handle, cacheToDisc=False)
