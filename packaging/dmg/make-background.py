#!/usr/bin/env python3
"""Render the DMG window background: packaging/dmg/background.tiff.

Same motif as the Windows installer (packaging/installer/wizard-*.png): the
Crater wordmark in Funnel Sans and the splash's rings around the logo's cyan
disc. Here the rings sit around the app icon, so the icon takes the disc's
place, and an arrow points to Applications.

Light, unlike the dark Windows wizard, because Finder draws the icon labels
("Crater", "Applications") itself: black in light mode (the default), white
in dark mode. No background suits both, and black labels on the dark panel
colour were close to invisible. The rings leave a gap at the bottom so the
label under the icon isn't drawn across them.

The layout numbers must match packaging/dmg/settings.py (window size and
icon centres). Output is a two-resolution TIFF (1x + 2x) so Retina screens
get a sharp image; Finder picks the right one.

    pip install pillow
    python3 packaging/dmg/make-background.py

Run it again after changing anything here, and commit background.tiff.
"""

import math
import pathlib
import subprocess
import tempfile

from PIL import Image, ImageDraw, ImageFont

HERE = pathlib.Path(__file__).resolve().parent
FONT = HERE.parent.parent / "app/resources/fonts/FunnelSans-VariableFont_wght.ttf"

# Window content size in points, and icon centres. Keep in sync with settings.py.
W, H = 640, 400
APP_XY = (170, 235)
APPS_XY = (470, 235)

BG = (0xF7, 0xF7, 0xF8)       # Theme bgContent (light)
CYAN = (0x3A, 0xC8, 0xD4)     # the logo's disc
ARROW = (0x1F, 0xA5, 0xB1)    # the disc's cyan, darkened to hold on white
TITLE = (0x18, 0x18, 0x1B)    # Theme textPrimary (light)
SUBTLE = (0x52, 0x52, 0x5B)   # Theme textSecondary (light)
LABEL_HALF_WIDTH = 48         # half the width kept clear for the icon label


def font(size, weight):
    f = ImageFont.truetype(str(FONT), size)
    f.set_variation_by_axes([weight])
    return f


def render(scale):
    s = lambda v: round(v * scale)
    img = Image.new("RGB", (s(W), s(H)), BG)
    d = ImageDraw.Draw(img)

    # Rings around the app icon, fading outwards like the wizard art, open at
    # the bottom where Finder puts the label. Pillow measures arc angles
    # clockwise from 3 o'clock, so straight down is 90 degrees.
    cx, cy = APP_XY
    for r, alpha in ((76, 0.75), (92, 0.55), (108, 0.40), (126, 0.28)):
        c = tuple(round(BG[i] + (CYAN[i] - BG[i]) * alpha) for i in range(3))
        gap = math.degrees(math.asin(min(1.0, LABEL_HALF_WIDTH / r)))
        d.arc([s(cx - r), s(cy - r), s(cx + r), s(cy + r)],
              start=90 + gap, end=450 - gap, fill=c, width=s(2))

    # Title and instruction, centred above the icons.
    title = "Crater"
    f_title = font(s(30), 600)
    tw = d.textlength(title, font=f_title)
    d.text(((s(W) - tw) / 2, s(34)), title, font=f_title, fill=TITLE)
    hint = "Drag Crater into Applications to install"
    f_hint = font(s(14), 400)
    hw = d.textlength(hint, font=f_hint)
    d.text(((s(W) - hw) / 2, s(76)), hint, font=f_hint, fill=SUBTLE)

    # Arrow from the app towards Applications, in the disc's cyan.
    y = APP_XY[1]
    x0, x1 = 308, 392   # between the outer ring (x 296) and the folder (x 414)
    d.line([s(x0), s(y), s(x1 - 10), s(y)], fill=ARROW, width=s(4))
    d.polygon([(s(x1), s(y)), (s(x1 - 16), s(y - 11)), (s(x1 - 16), s(y + 11))], fill=ARROW)
    return img


def main():
    with tempfile.TemporaryDirectory() as tmp:
        one = pathlib.Path(tmp) / "background.png"
        two = pathlib.Path(tmp) / "background@2x.png"
        render(1).save(one, dpi=(72, 72))
        render(2).save(two, dpi=(144, 144))
        out = HERE / "background.tiff"
        subprocess.run(["tiffutil", "-cathidpicheck", str(one), str(two),
                        "-out", str(out)], check=True)
        print(f"wrote {out}")


if __name__ == "__main__":
    main()
