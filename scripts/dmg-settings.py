# Layout of the installer window, read by dmgbuild (see scripts/make-dmg.sh).
# The background artwork in scripts/make-dmg-background.swift is drawn around these positions.

filesystem = "HFS+"
format = "UDZO"

files = ["Blink.app"]
symlinks = {"Applications": "/Applications"}

icon = "Resources/AppIcon.icns"
background = "Resources/dmg-background.png"  # dmgbuild adds the @2x version next to it

default_view = "icon-view"
# The artwork is 660 × 420; the title bar takes another 32 points.
window_rect = ((240, 240), (660, 452))
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 128
text_size = 13
icon_locations = {
    "Blink.app": (180, 215),
    "Applications": (480, 215),
}
