# SPDX-License-Identifier: GPL-2.0-only
import os
import sys
import time
from pathlib import Path

import xbmc
import xbmcgui
import bigpicture


def main():
    args = sys.argv[1:]
    if args == ["refresh"]:
        xbmcgui.Window(10000).setProperty("SteamVersion", str(time.time_ns()))
        return
    action = ""
    if args and args[0] in ("run", "install"):
        action = ":".join(args)
        if not bigpicture.valid(action):
            return
        if args[0] == "install" and not xbmcgui.Dialog().yesno("Steam", "Open Steam to install this game?"):
            return
    if xbmc.Player().isPlaying():
        if not xbmcgui.Dialog().yesno("Steam Big Picture", "Stop playback and open Steam?"):
            return
        xbmc.Player().stop()
    request = os.getenv("KODI_STEAM_REQUEST")
    if request:
        try:
            with Path(request).open("x") as file:
                file.write(action)
        except FileExistsError:
            return
        xbmc.executebuiltin("Quit")
        return

    # Normal desktop launch. Keep the user's existing desktop session intact.
    env = os.environ.copy()
    for key in ("LD_LIBRARY_PATH", "PYTHONPATH", "PYTHONHOME", "KODI_HOME", "KODI_AE_SINK"):
        env.pop(key, None)
    if action:
        bigpicture.game(action, env)
    else:
        bigpicture.launch(env)
    xbmc.executebuiltin("Minimize")


try:
    main()
except OSError as error:
    xbmc.log("Steam Big Picture: " + str(error), xbmc.LOGERROR)
    xbmcgui.Dialog().ok("Steam Big Picture", str(error))
