# SPDX-License-Identifier: GPL-2.0-only
import os
import xbmcgui

error = os.getenv("KODI_STEAM_ERROR")
if error:
    xbmcgui.Dialog().notification("Steam Big Picture", error, xbmcgui.NOTIFICATION_ERROR, 9000)
