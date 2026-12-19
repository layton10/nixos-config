"""Stream the active GTK 3 palette to Quickshell while the menu is open."""
import json
import os
import gi
gi.require_version("Gtk", "3.0")
from gi.repository import Gio, GLib, Gtk, Pango

settings = Gtk.Settings.get_default()
if not settings:
    raise SystemExit("GTK needs a graphical session")
source = Gio.SettingsSchemaSource.get_default()
schema = source.lookup("org.gnome.desktop.interface", True) if source else None
interface = Gio.Settings.new_full(schema, None, None) if schema else None
window = Gtk.Window()
entry = Gtk.Entry()
box = Gtk.Box()
window.add(box)
box.add(entry)
rows = Gtk.ListBox()
box.add(rows)
row = Gtk.ListBoxRow()
rows.add(row)
box.show_all()
normal = Gtk.StateFlags.NORMAL
selected = Gtk.StateFlags.SELECTED
pending = 0
previous = None


def color(rgba):
    return "#" + "".join(f"{round(255 * max(0, min(x, 1))):02x}"
                          for x in (rgba.red, rgba.green, rgba.blue))


def named(context, *names, fallback):
    for name in names:
        found, value = context.lookup_color(name)
        if found and value.alpha > 0.1:
            return color(value)
    return fallback


def background(context, state, fallback):
    value = context.get_background_color(state)
    return color(value) if value.alpha > 0.5 else fallback


def publish():
    global previous, pending
    pending = 0
    win = window.get_style_context()
    field = entry.get_style_context()
    item = row.get_style_context()
    fg = color(win.get_color(normal))
    bg = background(win, normal, named(win, "theme_bg_color", "window_bg_color",
                                      fallback="#fafafa" if fg < "#808080" else "#252525"))
    base = background(field, normal, named(field, "theme_base_color", fallback=bg))
    accent = named(item, "theme_selected_bg_color", "accent_bg_color", "selected_bg_color",
                   fallback=background(item, selected, fg))
    ink = named(item, "theme_selected_fg_color", "accent_fg_color", "selected_fg_color",
                fallback=color(item.get_color(selected)))
    if ink == accent:
        ink = bg
    font = Pango.FontDescription.from_string(settings.get_property("gtk-font-name") or "Sans 10")
    payload = dict(name=settings.get_property("gtk-theme-name"), window=bg, fg=fg,
                   base=base, text=color(field.get_color(normal)), accent=accent, ink=ink,
                   danger=named(win, "error_color", "destructive_color", fallback=fg),
                   family=font.get_family() or "Sans", size=font.get_size()/Pango.SCALE,
                   pixels=font.get_size_is_absolute())
    if payload != previous:
        print(json.dumps(payload), flush=True)
        previous = payload
    return False


def schedule(*_):
    global pending
    if pending:
        GLib.source_remove(pending)
    # Let GTK settle on the first event-loop iteration. Only debounce later changes.
    if previous is None:
        pending = GLib.idle_add(publish)
    else:
        pending = GLib.timeout_add(65, publish)


def apply_desktop(_, key):
    # Some Wayland compositors don't relay settings through XSettings.
    if key == "gtk-theme" and not os.environ.get("GTK_THEME"):
        settings.set_property("gtk-theme-name", interface.get_string(key))
    if key == "font-name":
        settings.set_property("gtk-font-name", interface.get_string(key))
    if key == "color-scheme":
        settings.set_property("gtk-application-prefer-dark-theme",
                              interface.get_string(key) == "prefer-dark")
    schedule()


if interface:
    for key in ("gtk-theme", "font-name", "color-scheme"):
        if schema.has_key(key):
            interface.connect("changed::" + key, apply_desktop)
            if interface.get_user_value(key) is not None:
                apply_desktop(interface, key)
            else:
                interface.get_value(key)  # subscribe even when using schema defaults
for key in ("gtk-theme-name", "gtk-font-name", "gtk-application-prefer-dark-theme"):
    settings.connect("notify::" + key, schedule)
window.connect("style-updated", schedule)
entry.connect("style-updated", schedule)
schedule()
Gtk.main()
