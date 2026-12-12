# dmgbuild settings for Crater's DMG (used by scripts/release.sh).
#
# dmgbuild writes the Finder window layout (.DS_Store) directly instead of
# scripting Finder, so it works the same on CI runners as on a desktop.
# release.sh passes the app and background paths with -D (dmgbuild runs this
# file without __file__, so it can't find its own folder):
#   dmgbuild -s packaging/dmg/settings.py -D app=/path/Crater.app \
#            -D background=packaging/dmg/background.tiff "Crater 0.8.1" out.dmg
#
# Window size and icon centres must match make-background.py.

import os.path

app = defines["app"]  # noqa: F821 (injected by dmgbuild)
app_name = os.path.basename(app)

format = "UDZO"
filesystem = "HFS+"
files = [app]
symlinks = {"Applications": "/Applications"}

background = defines["background"]  # noqa: F821
window_rect = ((200, 120), (640, 400))
default_view = "icon-view"
show_status_bar = False
show_tab_view = False
show_toolbar = False
show_pathbar = False
show_sidebar = False

icon_size = 112
text_size = 13
arrange_by = None
icon_locations = {
    app_name: (170, 235),
    "Applications": (470, 235),
}
# No hide_extensions: dmgbuild hides ".app" by setting a Finder-info flag on
# the bundle, and codesign --strict then rejects it ("resource fork, Finder
# information, or similar detritus not allowed").
