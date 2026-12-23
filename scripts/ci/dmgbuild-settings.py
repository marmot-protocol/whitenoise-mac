"""dmgbuild settings for the White Noise macOS Direct DMG installer.

Invoked from scripts/ci/build-dmg.sh:
  dmgbuild -s scripts/ci/dmgbuild-settings.py \
    -D app="/path/to/White Noise.app" \
    -D background="Config/dmg/background.png" \
    "White Noise" \
    output.dmg
"""

import os

app_path = defines["app"]
app_name = os.path.basename(app_path)
background_path = defines.get("background", "Config/dmg/background.png")

format = "UDZO"

files = [app_path]
symlinks = {"Applications": "/Applications"}

# Custom volume icon using the app bundle's own .icns when present.
app_icns = os.path.join(app_path, "Contents", "Resources", "AppIcon.icns")
if os.path.isfile(app_icns):
    icon = app_icns

# Finder window geometry (matches Config/dmg/background.png 660x400 + @2x Retina).
background = background_path
window_rect = ((200, 140), (660, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

# Large 128pt icons centered on the left/right of the arrow in the background.
icon_size = 128
text_size = 13
icon_locations = {
    app_name: (180, 190),
    "Applications": (480, 190),
}
