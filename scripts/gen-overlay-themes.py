#!/usr/bin/env python3
"""Generates the Timers & messages (overlay) theme kind migration and its
built-in themes.

The audience overlay (LiveMessages: a countdown, a count up, the time of
day or a short message, drawn over whatever is on the audience screen) had
one fixed look: white text, Crater's own font, a black or dimmed backdrop,
at the top, centre or bottom. Churches want it to look like the rest of
their screens, so it becomes a theme kind, 'overlay', edited in the same
theme editor as everything else.

An overlay theme carries one design per thing the overlay shows, with
these ids (ThemeTokens.h):

  countdown   a countdown and its caption (the default design)
  countUp     a count up and its caption
  clock       the time of day
  message     a free-text message

and two text linkages (docs/theme-schema.md):

  overlayText      the countdown / count up / clock / message
  overlayCaption   the caption under a countdown or count up

A theme missing one of the designs falls back to its default (countdown),
whose overlayText then carries the clock or the message instead, so a
one-design theme still works for everything.

Anything a design does not cover is transparent: the content underneath
shows through unless the design paints over it on purpose.

The built-ins reproduce the looks the overlay had before and add the
common church ones:

  Full screen   black, centred (the old default: centre + solid)
  Dimmed        the content dimmed behind centred text (old centre + dim)
  Lower third   a band across the bottom (old bottom)
  Top bar       a band across the top (old top)
  Corner        a small countdown in the bottom-right corner, for a
                walk-in loop or announcements playing underneath
  Text only     outlined text straight over the content, no backdrop
                (the old "no background")

Full screen is the first built-in, so ThemeService::defaultFor('overlay')
falls back to it and nothing changes for anyone who never picks another.

The kind is a CHECK constraint on themes.kind (V001, V015), which SQLite
can only change by rebuilding the table. The rebuild keeps every row, id
and column in place, and the AUTOINCREMENT high-water mark.

Outputs (both are committed; this script is not run at build time):
  core/src/db/migrations/app/V016__overlay_themes.sql
  docs/examples/overlay-<name>.theme.json   (readable reference copies)

Run from the repo root (qt/):
  python scripts/gen-overlay-themes.py
"""

import json
import pathlib
import sys

REPO = pathlib.Path(__file__).resolve().parent.parent
MIGRATION = REPO / "core/src/db/migrations/app/V016__overlay_themes.sql"
EXAMPLES = REPO / "docs/examples"

FONT = "Funnel Sans"
WHITE = "#ffffff"
SOFT = "#e8ecf1"


# ── Node helpers. Geometry is percent of a 1920x1080 canvas. ──────────────

def box(nid, name, x, y, w, h, color, opacity=1.0, z=1):
    return {"id": nid, "kind": "container",
            "style": {"x": x, "y": y, "width": w, "height": h, "z": z,
                      "opacity": opacity, "backgroundColor": color},
            "data": {"layerName": name}}


def text(nid, name, linkage, x, y, w, h, size, weight=700, align="center",
         valign="center", color=WHITE, digits=True, spacing=0, upper=False, z=3,
         outline=False):
    style = {"x": x, "y": y, "width": w, "height": h, "z": z, "opacity": 1,
             "color": color, "fontFamily": FONT, "fontPixelSize": size,
             "fontWeight": weight, "lineHeightMultiplier": 1.15,
             "textAlign": align, "verticalAlign": valign}
    if digits:
        style["tabularNumbers"] = True
    if spacing:
        style["letterSpacing"] = spacing
    if upper:
        style["textTransform"] = "uppercase"
    if outline:
        # Readable over any content: a black stroke and a soft shadow.
        style.update({"textOutlineColor": "#000000", "textOutlineWidth": 6,
                      "textOutlineSoftness": 0.2, "textShadowColor": "#000000",
                      "textShadowOffsetX": 0, "textShadowOffsetY": 4,
                      "textShadowBlur": 16})
    return {"id": nid, "kind": "text", "style": style,
            "data": {"layerName": name, "linkage": linkage,
                     "autoResize": True, "maxFontSize": size}}


def layouts(timer, clock, message):
    """timer(caption: bool) -> nodes; clock() -> nodes; message() -> nodes."""
    return [
        {"id": "countdown", "name": "Countdown", "default": True, "nodes": timer()},
        {"id": "countUp", "name": "Count up", "nodes": timer()},
        {"id": "clock", "name": "Clock", "nodes": clock()},
        {"id": "message", "name": "Message", "nodes": message()},
    ]


# ── The built-ins ──────────────────────────────────────────────────────────

def centred(backdrop_opacity):
    """Full screen (opacity 1), Dimmed (0.6) and Text only (no backdrop):
    text in the middle."""
    o = backdrop_opacity == 0

    def bg():
        return [] if o else [box("bg", "Backdrop", 0, 0, 100, 100, "#000000",
                                 backdrop_opacity, z=0)]

    def timer():
        return bg() + [
            text("time", "Time", "overlayText", 7, 28, 86, 30, 260, outline=o),
            text("caption", "Caption", "overlayCaption", 10, 60, 80, 10, 54,
                 weight=500, color=SOFT, digits=False, outline=o)]

    def clock():
        return bg() + [text("time", "Time", "overlayText", 7, 33, 86, 34, 260, outline=o)]

    def message():
        return bg() + [text("message", "Message", "overlayText", 8, 15, 84, 70, 110,
                            weight=600, digits=False, outline=o)]

    return layouts(timer, clock, message)


def band(top):
    """Lower third (top=False) and Top bar (top=True)."""
    y = 5 if top else 77
    h = 18

    def bg():
        return box("band", "Band", 0, y, 100, h, "#0b0d12", 0.82, z=0)

    def accent():
        return box("accent", "Accent", 0, y + (h if top else 0) - (0.5 if top else 0),
                   100, 0.5, "#67e8f9", 1.0, z=1)

    def timer():
        return [bg(), accent(),
                text("caption", "Caption", "overlayCaption", 5, y + 3, 55, h - 6, 56,
                     weight=500, align="left", color=SOFT, digits=False),
                text("time", "Time", "overlayText", 60, y + 2, 35, h - 4, 120,
                     align="right")]

    def clock():
        return [bg(), accent(),
                text("time", "Time", "overlayText", 5, y + 2, 90, h - 4, 120)]

    def message():
        return [bg(), accent(),
                text("message", "Message", "overlayText", 5, y + 2, 90, h - 4, 64,
                     weight=600, digits=False)]

    return layouts(timer, clock, message)


def corner():
    """A small card in the bottom-right corner."""
    def card(h):
        return box("card", "Card", 70, 93 - h, 27, h, "#0b0d12", 0.85, z=0)

    def timer():
        return [card(17),
                text("caption", "Caption", "overlayCaption", 72, 78, 23, 4.5, 30,
                     weight=600, color="#9aa6b2", digits=False, spacing=2, upper=True),
                text("time", "Time", "overlayText", 72, 82.5, 23, 9, 110)]

    def clock():
        return [card(12), text("time", "Time", "overlayText", 72, 82.5, 23, 9, 110)]

    def message():
        return [card(17), text("message", "Message", "overlayText", 72, 77.5, 23, 14, 44,
                               weight=600, digits=False)]

    return layouts(timer, clock, message)


THEMES = [
    ("Full screen", "full-screen", centred(1.0)),
    ("Dimmed", "dimmed", centred(0.6)),
    ("Lower third", "lower-third", band(top=False)),
    ("Top bar", "top-bar", band(top=True)),
    ("Corner", "corner", corner()),
    ("Text only", "text-only", centred(0)),
]


def tokens(lays):
    return {"version": 3, "canvas": {"width": 1920, "height": 1080}, "layouts": lays}


def sql_literal(s):
    return "'" + s.replace("'", "''") + "'"


REBUILD = """
-- 1. Let themes.kind hold 'overlay'. Same columns, same order, same rows
--    and ids (see V015, which this mirrors).
CREATE TEMP TABLE _themes_seq AS
    SELECT seq FROM sqlite_sequence WHERE name = 'themes';

CREATE TABLE themes_v16 (
    id             INTEGER PRIMARY KEY AUTOINCREMENT,
    kind           TEXT NOT NULL CHECK (kind IN ('song', 'scripture', 'presentation', 'strongs', 'overlay')),
    name           TEXT NOT NULL,
    tokens_json    TEXT NOT NULL,
    is_builtin     INTEGER NOT NULL DEFAULT 0 CHECK (is_builtin IN (0, 1)),
    created_at     INTEGER NOT NULL,
    updated_at     INTEGER NOT NULL,
    tokens_version INTEGER NOT NULL DEFAULT 1
);
INSERT INTO themes_v16 (id, kind, name, tokens_json, is_builtin, created_at, updated_at, tokens_version)
    SELECT id, kind, name, tokens_json, is_builtin, created_at, updated_at, tokens_version FROM themes;
DROP TABLE themes;
ALTER TABLE themes_v16 RENAME TO themes;
CREATE INDEX idx_themes_kind ON themes(kind);

UPDATE sqlite_sequence
   SET seq = MAX(seq, COALESCE((SELECT seq FROM _themes_seq), 0))
 WHERE name = 'themes';
DROP TABLE _themes_seq;
"""


def main():
    EXAMPLES.mkdir(parents=True, exist_ok=True)
    seeds = ["""
-- 2. The built-in Timers & messages themes, in picker order. Full screen
--    is first, so it is the default until someone picks another: the
--    overlay looks as it always has."""]
    for name, slug, lays in THEMES:
        tok = tokens(lays)
        compact = json.dumps(tok, separators=(",", ":"), ensure_ascii=False)
        seeds.append(f"""
INSERT INTO themes (kind, name, tokens_json, is_builtin, tokens_version, created_at, updated_at)
SELECT 'overlay', {sql_literal(name)}, {sql_literal(compact)}, 1, 3,
       CAST(strftime('%s','now') AS INTEGER) * 1000,
       CAST(strftime('%s','now') AS INTEGER) * 1000
 WHERE NOT EXISTS (SELECT 1 FROM themes
                    WHERE kind = 'overlay' AND is_builtin = 1 AND name = {sql_literal(name)});""")
        readable = {"name": name, "kind": "overlay", "tokens": tok}
        (EXAMPLES / f"overlay-{slug}.theme.json").write_text(
            json.dumps(readable, indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8")

    header = """\
-- App schema v16 - Timers & messages (the audience overlay) get a theme kind.
--
-- GENERATED by scripts/gen-overlay-themes.py. Edit that script and re-run
-- it; hand edits here are lost. The same generator writes readable copies
-- of the themes to docs/examples/overlay-*.theme.json.
--
-- Adds 'overlay' to themes.kind and seeds six built-in overlay themes.
-- Full screen, the first, reproduces the overlay's old default look, so
-- nothing on screen changes until someone picks another.
--
-- tokens_version is stamped 3 explicitly (see V006 and V011 for why).
"""
    MIGRATION.write_text(header + REBUILD + "".join(seeds) + "\n",
                         encoding="utf-8")
    print(f"wrote {MIGRATION.relative_to(REPO)} ({MIGRATION.stat().st_size} bytes)")
    return 0


if __name__ == "__main__":
    sys.exit(main())
