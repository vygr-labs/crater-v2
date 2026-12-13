// SPDX-License-Identifier: GPL-3.0-or-later
// Copyright (C) 2024-2026 Eyetu Kingsley. Part of Crater, see LICENSE and NOTICE.

#include "crater/ThemeService.h"
#include "crater/ThemePrompt.h"
#include "crater/ThemeTokens.h"

#include "bundle/Zip.h"
#include "crater/FontService.h"
#include "crater/MediaService.h"
#include "crater/Version.h"
#include "crater/value/MediaItem.h"
#include "db/Connection.h"
#include "db/DbPaths.h"
#include "db/Error.h"
#include "db/Statement.h"
#include "db/Transaction.h"

#include <QColor>
#include <QCryptographicHash>
#include <QDateTime>
#include <QDebug>
#include <QDir>
#include <QFile>
#include <QFileInfo>
#include <QHash>
#include <QJsonArray>
#include <QJsonDocument>
#include <QJsonObject>
#include <QPointer>
#include <QRegularExpression>
#include <QSaveFile>
#include <QSet>
#include <QUuid>
#include <QtConcurrent>

#include <cmath>
#include <optional>

namespace crater {

namespace {

QVariantMap parseTokens(const QString& json)
{
    if (json.isEmpty()) return {};
    const auto doc = QJsonDocument::fromJson(json.toUtf8());
    if (doc.isObject()) return doc.object().toVariantMap();
    return {};
}

QString serializeTokens(const QVariantMap& tokens)
{
    return QString::fromUtf8(
        QJsonDocument(QJsonObject::fromVariantMap(tokens)).toJson(QJsonDocument::Compact));
}

// Maps v1 layout.verticalAlignment ("top"|"center"|"bottom") to v2
// style.verticalAlign ("start"|"center"|"end"). Returns "center" on miss.
QString mapVerticalAlign(const QString& v1)
{
    if (v1 == QLatin1String("top"))    return QStringLiteral("start");
    if (v1 == QLatin1String("bottom")) return QStringLiteral("end");
    return QStringLiteral("center");
}

// Returns the default text linkage for a theme kind. song -> lyric,
// scripture -> scriptureText, presentation -> presentationBody,
// strongs -> strongsText, overlay -> overlayText.
//
// Presentation used to default to `custom` (a literal string baked into
// the theme) because there was no presentation CONTENT for a linkage to
// point at -- decks did not exist. Now they do, so a new presentation
// theme's text node binds the live slide body instead of a fixed string
// that would show the same words on every slide.
QString defaultLinkageFor(const QString& kind)
{
    if (kind == QLatin1String("song"))      return QStringLiteral("lyric");
    if (kind == QLatin1String("scripture")) return QStringLiteral("scriptureText");
    if (kind == QLatin1String("presentation")) return QStringLiteral("presentationBody");
    if (kind == QLatin1String("strongs"))   return QStringLiteral("strongsText");
    if (kind == QLatin1String("overlay"))   return QStringLiteral("overlayText");
    return QStringLiteral("custom");
}

// Rewrites a v1 token shape ({background, text, layout, transition}) into
// the v2 node-based shape ({version, canvas, nodes}). The transition field
// is intentionally dropped — transitions are now a property of the
// projection layer, not the theme. Visual parity is the goal, not pixel
// parity: padding (px) becomes a 5% inset (~96px at 1920 wide).
QVariantMap buildV2FromV1(const QString& kind, const QVariantMap& v1)
{
    const auto bg     = v1.value("background").toMap();
    const auto text   = v1.value("text").toMap();
    const auto layout = v1.value("layout").toMap();

    const QString bgColor      = bg.value("color", "#0a0a0d").toString();
    const QString fontFamily   = text.value("fontFamily", "Segoe UI Variable Display").toString();
    const int     fontSize     = text.value("fontPixelSize", 64).toInt();
    const int     fontWeight   = text.value("fontWeight", 500).toInt();
    const QString fgColor      = text.value("color", "#f5f5f0").toString();
    const double  lineHeight   = text.value("lineHeightMultiplier", 1.25).toDouble();
    const double  letterSpace  = text.value("letterSpacing", 0.0).toDouble();
    const QString hAlign       = layout.value("horizontalAlignment", "center").toString();
    const QString vAlign       = mapVerticalAlign(layout.value("verticalAlignment", "center").toString());

    QVariantMap containerStyle;
    containerStyle["x"]               = 0;
    containerStyle["y"]               = 0;
    containerStyle["width"]           = 100;
    containerStyle["height"]          = 100;
    containerStyle["z"]               = 0;
    containerStyle["opacity"]         = 1;
    containerStyle["backgroundColor"] = bgColor;

    QVariantMap containerData;
    containerData["layerName"]    = QStringLiteral("Background");
    containerData["mediaId"]      = QVariant::fromValue(nullptr);
    containerData["bgOpacity"]    = 1;
    containerData["overlayColor"] = QVariant::fromValue(nullptr);

    QVariantMap container;
    container["id"]    = QStringLiteral("bg");
    container["kind"]  = QStringLiteral("container");
    container["style"] = containerStyle;
    container["data"]  = containerData;

    QVariantMap textStyle;
    textStyle["x"]                    = 5;     // 5% inset on all sides
    textStyle["y"]                    = 35;    // centered band
    textStyle["width"]                = 90;
    textStyle["height"]               = 30;
    textStyle["z"]                    = 10;
    textStyle["opacity"]              = 1;
    textStyle["color"]                = fgColor;
    textStyle["fontFamily"]           = fontFamily;
    textStyle["fontPixelSize"]        = fontSize;
    textStyle["fontWeight"]           = fontWeight;
    textStyle["lineHeightMultiplier"] = lineHeight;
    textStyle["letterSpacing"]        = letterSpace;
    textStyle["textAlign"]            = hAlign;
    textStyle["verticalAlign"]        = vAlign;

    QVariantMap textData;
    textData["layerName"]   = (kind == QLatin1String("song"))         ? QStringLiteral("Lyric")
                            : (kind == QLatin1String("scripture"))    ? QStringLiteral("Verse")
                            : (kind == QLatin1String("presentation")) ? QStringLiteral("Body")
                            : (kind == QLatin1String("strongs"))      ? QStringLiteral("Definition")
                            : (kind == QLatin1String("overlay"))      ? QStringLiteral("Countdown")
                                                                      : QStringLiteral("Text");
    textData["linkage"]     = defaultLinkageFor(kind);
    textData["autoResize"]  = true;
    textData["maxFontSize"] = 220;
    if (textData.value("linkage").toString() == QLatin1String("custom"))
        textData["text"] = QString();

    QVariantMap textNode;
    textNode["id"]    = QStringLiteral("txt");
    textNode["kind"]  = QStringLiteral("text");
    textNode["style"] = textStyle;
    textNode["data"]  = textData;

    QVariantList nodes;
    nodes.append(container);
    nodes.append(textNode);

    QVariantMap canvas;
    canvas["width"]  = 1920;
    canvas["height"] = 1080;

    QVariantMap tokens;
    tokens["version"] = 2;
    tokens["canvas"]  = canvas;
    tokens["nodes"]   = nodes;
    return tokens;
}

// --- Validation -----------------------------------------------------------
//
// Hand-written validator for v2 tokens. Returns an empty list when the
// input is well-formed. Each error string is human-readable and pinned to
// the JSON path that failed ("nodes[2].style.opacity must be 0..1") so the
// editor can surface them inline. Called from importThemeFile, create,
// and update — but never during preview rendering, which must tolerate
// partial in-progress state.

bool isFiniteNumber(const QVariant& v)
{
    if (!v.canConvert<double>()) return false;
    bool ok = false;
    const double d = v.toDouble(&ok);
    return ok && std::isfinite(d);
}

bool inRange(double v, double lo, double hi) { return v >= lo && v <= hi; }

bool isHexColor(const QString& s)
{
    return QColor(s).isValid();
}

void validateStyleCommon(const QVariantMap& style, int idx, QStringList& errs)
{
    const auto mustBeIn = [&](const char* field, double lo, double hi) {
        if (!isFiniteNumber(style.value(field))) {
            errs << QStringLiteral("nodes[%1].style.%2 must be a number").arg(idx).arg(field);
            return;
        }
        const double v = style.value(field).toDouble();
        if (!inRange(v, lo, hi))
            errs << QStringLiteral("nodes[%1].style.%2 must be %3..%4")
                        .arg(idx).arg(field).arg(lo).arg(hi);
    };
    // A node may start off the canvas (a slide-in lower third, an image
    // bleeding past the edge). The editor's drag, arrow-nudge and X/Y
    // inputs all allow -200..200, so saving has to accept the same range
    // or a theme the editor built can never be saved.
    mustBeIn("x", -200.0, 200.0);
    mustBeIn("y", -200.0, 200.0);
    mustBeIn("width",  0.0, 100.0);
    mustBeIn("height", 0.0, 100.0);

    if (style.contains("opacity")) {
        if (!isFiniteNumber(style.value("opacity")) ||
            !inRange(style.value("opacity").toDouble(), 0.0, 1.0))
            errs << QStringLiteral("nodes[%1].style.opacity must be 0..1").arg(idx);
    }
    if (style.contains("z") && !style.value("z").canConvert<int>())
        errs << QStringLiteral("nodes[%1].style.z must be an integer").arg(idx);
    if (style.contains("rotation") && !isFiniteNumber(style.value("rotation")))
        errs << QStringLiteral("nodes[%1].style.rotation must be a finite number").arg(idx);
}

void validateTextNode(const QVariantMap& n, int idx, QStringList& errs)
{
    const auto style = n.value("style").toMap();
    const auto data  = n.value("data").toMap();

    if (!style.contains("color") || !isHexColor(style.value("color").toString()))
        errs << QStringLiteral("nodes[%1].style.color must be a valid hex color").arg(idx);

    if (style.contains("fontPixelSize") && style.value("fontPixelSize").toInt() <= 0)
        errs << QStringLiteral("nodes[%1].style.fontPixelSize must be > 0").arg(idx);

    if (style.contains("fontWeight")) {
        const int w = style.value("fontWeight").toInt();
        if (w < 100 || w > 900 || (w % 100) != 0)
            errs << QStringLiteral("nodes[%1].style.fontWeight must be 100..900 in steps of 100").arg(idx);
    }
    if (style.contains("lineHeightMultiplier") &&
        !inRange(style.value("lineHeightMultiplier").toDouble(), 0.5, 3.0))
        errs << QStringLiteral("nodes[%1].style.lineHeightMultiplier must be 0.5..3.0").arg(idx);

    if (style.contains("letterSpacing") &&
        !inRange(style.value("letterSpacing").toDouble(), -2.0, 10.0))
        errs << QStringLiteral("nodes[%1].style.letterSpacing must be -2..10").arg(idx);

    // Drop shadow — all four fields are optional. The renderer keys "is
    // shadow active?" off textShadowColor being a non-empty string, so an
    // empty string is the accepted sentinel for "shadow off" without the
    // schema needing a separate toggle boolean.
    if (style.contains("textShadowOffsetX") &&
        (!isFiniteNumber(style.value("textShadowOffsetX")) ||
         !inRange(style.value("textShadowOffsetX").toDouble(), -50.0, 50.0)))
        errs << QStringLiteral("nodes[%1].style.textShadowOffsetX must be -50..50").arg(idx);
    if (style.contains("textShadowOffsetY") &&
        (!isFiniteNumber(style.value("textShadowOffsetY")) ||
         !inRange(style.value("textShadowOffsetY").toDouble(), -50.0, 50.0)))
        errs << QStringLiteral("nodes[%1].style.textShadowOffsetY must be -50..50").arg(idx);
    if (style.contains("textShadowBlur") &&
        (!isFiniteNumber(style.value("textShadowBlur")) ||
         !inRange(style.value("textShadowBlur").toDouble(), 0.0, 50.0)))
        errs << QStringLiteral("nodes[%1].style.textShadowBlur must be 0..50").arg(idx);
    if (style.contains("textShadowColor")) {
        const QString c = style.value("textShadowColor").toString();
        if (!c.isEmpty() && !isHexColor(c))
            errs << QStringLiteral("nodes[%1].style.textShadowColor must be a valid hex color or empty").arg(idx);
    }

    // Outline — optional, same sentinel convention as the shadow: an empty
    // textOutlineColor means "no outline".
    if (style.contains("textOutlineWidth") &&
        (!isFiniteNumber(style.value("textOutlineWidth")) ||
         !inRange(style.value("textOutlineWidth").toDouble(), 0.0, 30.0)))
        errs << QStringLiteral("nodes[%1].style.textOutlineWidth must be 0..30").arg(idx);
    if (style.contains("textOutlineSoftness") &&
        (!isFiniteNumber(style.value("textOutlineSoftness")) ||
         !inRange(style.value("textOutlineSoftness").toDouble(), 0.0, 1.0)))
        errs << QStringLiteral("nodes[%1].style.textOutlineSoftness must be 0..1").arg(idx);
    if (style.contains("textOutlineColor")) {
        const QString c = style.value("textOutlineColor").toString();
        if (!c.isEmpty() && !isHexColor(c))
            errs << QStringLiteral("nodes[%1].style.textOutlineColor must be a valid hex color or empty").arg(idx);
    }

    static const QSet<QString> hAligns{ "left", "center", "right" };
    if (style.contains("textAlign") && !hAligns.contains(style.value("textAlign").toString()))
        errs << QStringLiteral("nodes[%1].style.textAlign must be left|center|right").arg(idx);

    static const QSet<QString> vAligns{ "start", "center", "end" };
    if (style.contains("verticalAlign") && !vAligns.contains(style.value("verticalAlign").toString()))
        errs << QStringLiteral("nodes[%1].style.verticalAlign must be start|center|end").arg(idx);

    static const QSet<QString> tCases{ "none", "uppercase", "lowercase", "capitalize" };
    if (style.contains("textTransform") && !tCases.contains(style.value("textTransform").toString()))
        errs << QStringLiteral("nodes[%1].style.textTransform must be none|uppercase|lowercase|capitalize").arg(idx);

    // presentationTitle / presentationBody bind a deck slide's heading and
    // content. Deliberately NOT scoped to presentation-kind themes: linkage
    // is already cross-kind by design (scriptureRef resolves to the item
    // title for every kind, which is how several song themes show the song
    // name), and a per-kind whitelist here would reject themes the renderer
    // handles perfectly well.
    //
    // presentationSubtitle / presentationBodyRight are the v3 slots a title
    // design and a two-column design bind. They are plain text linkages
    // like the rest; nothing in the paint path had to change for them. A
    // theme that never declares one simply leaves that slide field unread,
    // and the editor derives which fields to offer by scanning for exactly
    // these linkages (crater::tokens::layoutSlots).
    //
    // songCredits is a song's author / CCLI line. Its text follows Settings >
    // Song > Show author / Show CCLI number, and a theme that carries one
    // replaces the projector's fallback credits line.
    //
    // strongs* bind a Strong's entry: the word ("G26 · ἀγάπη (agápē)"), its
    // part of speech, the page of the entry that is up and where that page
    // is in the entry ("1 / 3", empty for a one-page entry). Cross-kind like
    // the rest.
    //
    // overlayText / overlayCaption bind the audience overlay (Timers &
    // messages themes): the countdown, count up, clock or message, and the
    // caption under a countdown or count up.
    //
    // scriptureRefRight / scriptureTextRight are the right-hand passage of
    // a split screen slide (ThemeTokens.h, kLayoutSplit). A theme rarely
    // names them itself: the split design derived from its one-passage
    // design binds them.
    static const QSet<QString> linkages{ "scriptureRef", "scriptureText", "lyric",
                                         "scriptureRefRight", "scriptureTextRight",
                                         "presentationTitle", "presentationBody",
                                         "presentationSubtitle", "presentationBodyRight",
                                         "songCredits",
                                         "strongsWord", "strongsPartOfSpeech",
                                         "strongsPage", "strongsText",
                                         "overlayText", "overlayCaption",
                                         "custom" };
    if (!data.contains("linkage") || !linkages.contains(data.value("linkage").toString()))
        errs << QStringLiteral("nodes[%1].data.linkage must be scriptureRef|scriptureText|lyric|"
                               "presentationTitle|presentationBody|presentationSubtitle|"
                               "presentationBodyRight|songCredits|strongs*|overlayText|"
                               "overlayCaption|custom").arg(idx);

    // Recolours scripture verse numbers in this box (NodeRenderer). DSL
    // colours take #rgb or #rrggbb only, so alpha is refused here rather
    // than silently falling back to gold on the projector.
    if (data.contains("verseNumberColor")) {
        const QString c = data.value("verseNumberColor").toString();
        static const QRegularExpression dslHex(QStringLiteral("^#([0-9a-fA-F]{3}|[0-9a-fA-F]{6})$"));
        if (!dslHex.match(c).hasMatch())
            errs << QStringLiteral("nodes[%1].data.verseNumberColor must be #rgb or #rrggbb").arg(idx);
    }

    if (data.value("autoResize").toBool() && data.contains("maxFontSize") &&
        data.value("maxFontSize").toInt() <= 0)
        errs << QStringLiteral("nodes[%1].data.maxFontSize must be > 0 when autoResize is true").arg(idx);
}

void validateContainerNode(const QVariantMap& n, int idx, QStringList& errs)
{
    const auto style = n.value("style").toMap();
    if (style.contains("backgroundColor")) {
        const QString c = style.value("backgroundColor").toString();
        if (!c.isEmpty() && !isHexColor(c))
            errs << QStringLiteral("nodes[%1].style.backgroundColor must be a valid hex color").arg(idx);
    }
    for (const char* corner : { "borderTopLeftRadius", "borderTopRightRadius",
                                "borderBottomLeftRadius", "borderBottomRightRadius" }) {
        if (style.contains(corner) && style.value(corner).toDouble() < 0)
            errs << QStringLiteral("nodes[%1].style.%2 must be >= 0").arg(idx).arg(corner);
    }

    // A container's linkage is optional and has exactly one legal value.
    // "presentationImage" turns the container into a per-slide picture
    // placeholder: the renderer feeds it the slide's mediaId instead of the
    // theme's own data.mediaId. Anything else is a typo worth reporting --
    // silently ignoring it would leave an author staring at a picture
    // design that never shows a picture.
    const auto data = n.value("data").toMap();
    if (data.contains("linkage")) {
        const QString lk = data.value("linkage").toString();
        if (!lk.isEmpty() && lk != QLatin1String("presentationImage"))
            errs << QStringLiteral("nodes[%1].data.linkage on a container must be "
                                   "presentationImage or absent").arg(idx);
    }
}

// data.motion: how a node comes in, goes out and swaps its text. All of it
// is optional and a theme without it renders as before (see NodeMotion.qml
// for what each field does on screen). Checked strictly because a typo in a
// motion type or easing would otherwise play as a plain cut on a live
// stream, which nobody would think to trace back to the theme file.
void validateMotionPhase(const QVariant& v, int idx, const char* phase, QStringList& errs)
{
    if (v.isNull()) return;   // "in": null is the same as leaving it out
    const QString at = QStringLiteral("nodes[%1].data.motion.%2").arg(idx).arg(QLatin1String(phase));
    if (v.typeId() != QMetaType::QVariantMap) {
        errs << at + QStringLiteral(" must be an object");
        return;
    }
    const QVariantMap m = v.toMap();

    static const QSet<QString> types{ "fade", "slide", "wipe", "grow" };
    const QString type = m.value("type").toString();
    if (!types.contains(type)) {
        errs << at + QStringLiteral(".type must be fade|slide|wipe|grow");
        return;
    }

    if (m.contains("edge")) {
        static const QSet<QString> edges{ "bottom", "top", "left", "right" };
        const QString edge = m.value("edge").toString();
        const bool ok = edges.contains(edge)
                        || (type == QLatin1String("grow") && edge == QLatin1String("center"));
        if (!ok)
            errs << at + (type == QLatin1String("grow")
                              ? QStringLiteral(".edge must be bottom|top|left|right|center")
                              : QStringLiteral(".edge must be bottom|top|left|right"));
    }

    const auto number = [&](const char* field, double lo, double hi) {
        if (!m.contains(field)) return;
        if (!isFiniteNumber(m.value(field)) || !inRange(m.value(field).toDouble(), lo, hi))
            errs << at + QStringLiteral(".%1 must be %2..%3").arg(QLatin1String(field)).arg(lo).arg(hi);
    };
    number("distance", 0.0, 2000.0);
    number("duration", 0.0, 5000.0);
    number("delay",    0.0, 5000.0);

    if (m.contains("easing")) {
        const QVariant e = m.value("easing");
        static const QSet<QString> named{ "smooth", "out", "in", "inOut", "linear", "back" };
        bool ok = false;
        if (e.typeId() == QMetaType::QString) {
            ok = named.contains(e.toString());
        } else if (e.canConvert<QVariantList>()) {
            // A CSS cubic-bezier(x1, y1, x2, y2). The x values have to stay
            // in 0..1 or the curve doesn't describe time moving forward.
            const QVariantList c = e.toList();
            ok = c.size() == 4;
            for (int i = 0; ok && i < 4; ++i) {
                ok = isFiniteNumber(c[i]);
                if (ok && (i % 2) == 0) ok = inRange(c[i].toDouble(), 0.0, 1.0);
            }
        }
        if (!ok)
            errs << at + QStringLiteral(".easing must be smooth|out|in|inOut|linear|back "
                                        "or [x1, y1, x2, y2] with x in 0..1");
    }
}

void validateMotion(const QVariantMap& data, int idx, QStringList& errs)
{
    if (!data.contains("motion")) return;
    const QVariant v = data.value("motion");
    if (v.isNull()) return;
    if (v.typeId() != QMetaType::QVariantMap) {
        errs << QStringLiteral("nodes[%1].data.motion must be an object").arg(idx);
        return;
    }
    const QVariantMap m = v.toMap();
    validateMotionPhase(m.value("in"),  idx, "in",  errs);
    validateMotionPhase(m.value("out"), idx, "out", errs);

    const QVariant swap = m.value("swap");
    if (!swap.isNull() && m.contains("swap")) {
        if (swap.typeId() != QMetaType::QVariantMap) {
            errs << QStringLiteral("nodes[%1].data.motion.swap must be an object").arg(idx);
        } else {
            const QVariantMap s = swap.toMap();
            for (const char* f : { "out", "in" }) {
                if (s.contains(f) && (!isFiniteNumber(s.value(f))
                                      || !inRange(s.value(f).toDouble(), 0.0, 2000.0)))
                    errs << QStringLiteral("nodes[%1].data.motion.swap.%2 must be 0..2000")
                                .arg(idx).arg(QLatin1String(f));
            }
        }
    }
}

// One layout's worth of nodes. Node ids are unique WITHIN this list, not
// across the theme: duplicating a design is how a template is actually
// authored ("Title + content", duplicate, shrink the title -> "Section
// divider"), and theme-wide uniqueness would make every duplicate collide
// on every id. Nothing needs cross-layout uniqueness — a layout is
// resolved before the renderer ever sees a node, and data.group members
// are looked up inside the rendered list.
QStringList validateNodeList(const QVariantList& nodes)
{
    QStringList errs;
    if (nodes.isEmpty()) {
        errs << QStringLiteral("nodes must be a non-empty array");
        return errs;
    }

    QSet<QString> seenIds;
    for (int i = 0; i < nodes.size(); ++i) {
        const auto n = nodes[i].toMap();
        const QString id   = n.value("id").toString();
        const QString kind = n.value("kind").toString();
        if (id.isEmpty()) errs << QStringLiteral("nodes[%1].id missing").arg(i);
        else if (seenIds.contains(id))
            errs << QStringLiteral("duplicate node id: %1").arg(id);
        seenIds.insert(id);

        if (kind != QLatin1String("container") && kind != QLatin1String("text"))
            errs << QStringLiteral("nodes[%1].kind must be container|text").arg(i);

        validateStyleCommon(n.value("style").toMap(), i, errs);
        if (kind == QLatin1String("text"))      validateTextNode(n, i, errs);
        if (kind == QLatin1String("container")) validateContainerNode(n, i, errs);
        validateMotion(n.value("data").toMap(), i, errs);
    }
    return errs;
}

QStringList validateCanvas(const QVariantMap& t)
{
    QStringList errs;
    const auto canvas = t.value("canvas").toMap();
    if (canvas.value("width").toInt()  <= 0) errs << QStringLiteral("canvas.width must be > 0");
    if (canvas.value("height").toInt() <= 0) errs << QStringLiteral("canvas.height must be > 0");
    return errs;
}

QStringList validateTokensV2(const QVariantMap& t)
{
    QStringList errs;
    if (t.value("version").toInt() != 2) {
        errs << QStringLiteral("version must be 2");
        // Don't bail — other errors are still useful for diagnostics.
    }
    errs += validateCanvas(t);
    errs += validateNodeList(t.value("nodes").toList());
    return errs;
}

// v3 — the same node rules, applied per LAYOUT. See ThemeTokens.h for why
// layouts exist and how a slide names one.
QStringList validateTokensV3(const QVariantMap& t)
{
    QStringList errs;
    if (t.value("version").toInt() != 3)
        errs << QStringLiteral("version must be 3");
    errs += validateCanvas(t);

    const auto layouts = t.value("layouts").toList();
    if (layouts.isEmpty()) {
        errs << QStringLiteral("layouts must be a non-empty array");
        return errs;
    }

    QSet<QString> seenLayoutIds;
    int defaults = 0;
    for (int i = 0; i < layouts.size(); ++i) {
        const auto l    = layouts[i].toMap();
        const QString id   = l.value("id").toString();
        const QString name = l.value("name").toString();

        if (id.isEmpty())
            errs << QStringLiteral("layouts[%1].id missing").arg(i);
        else if (seenLayoutIds.contains(id))
            errs << QStringLiteral("duplicate layout id: %1").arg(id);
        seenLayoutIds.insert(id);

        // A nameless layout is unpickable: the slide editor and the theme
        // editor both list designs by name, so an empty one renders as a
        // blank row the operator cannot tell apart from its neighbours.
        if (name.isEmpty())
            errs << QStringLiteral("layouts[%1].name must be non-empty").arg(i);

        if (l.value("default").toBool()) ++defaults;

        // Per-node errors are collected against this layout, then prefixed
        // with the layout's own identity. An author fixing "nodes[3].style
        // .color" needs to know WHICH design it is in, and naming it beats
        // an index they would have to count out by hand.
        const QStringList sub = validateNodeList(l.value("nodes").toList());
        const QString where = name.isEmpty()
            ? QStringLiteral("layouts[%1]").arg(i)
            : QStringLiteral("layouts[%1] \"%2\"").arg(i).arg(name);
        for (const QString& e : sub) errs << QStringLiteral("%1: %2").arg(where, e);
    }

    // Zero defaults is legal and resolves to the first layout (see
    // tokens::resolveLayout), which keeps a hand-authored theme working
    // without the flag. Two or more is an authoring mistake with a silent
    // outcome — whichever comes first in the array quietly wins — so it is
    // worth naming.
    if (defaults > 1)
        errs << QStringLiteral("only one layout may be marked \"default\" (found %1)").arg(defaults);

    return errs;
}

}  // namespace

struct ThemeService::Impl
{
    db::Connection conn;

    db::Statement selectAll;
    db::Statement selectById;
    db::Statement insertTheme;
    db::Statement updateTheme;
    db::Statement deleteTheme;
    db::Statement selectFirstBuiltinOfKind;
    db::Statement getKv;
    db::Statement setKv;
    db::Statement selectV1Rows;
    db::Statement updateRowToV2;
    db::Statement selectV2Rows;
    db::Statement updateRowToV3;
    db::Statement countByKindName;
    db::Statement selectIsBuiltin;

    std::optional<QList<Theme>> cachedAll;

    explicit Impl(const QString& path)
        : conn(path, db::OpenMode::ReadWriteCreate, QStringLiteral("ThemeService"))
        , selectAll(conn.prepare(QStringLiteral(
            "SELECT id, kind, name, tokens_json, is_builtin FROM themes ORDER BY kind, name")))
        , selectById(conn.prepare(QStringLiteral(
            "SELECT id, kind, name, tokens_json, is_builtin FROM themes WHERE id = ?")))
        , insertTheme(conn.prepare(QStringLiteral(
            // tokens_version is written explicitly. create()/import always
            // produce current tokens, but the column DEFAULTs to 1 (V003).
            // Omitting it tagged every new theme "v1", so the startup
            // migrateRowsToV2() pass re-ran buildV2FromV1() over already-v2
            // JSON and clobbered it to a blank default on the NEXT launch.
            // The same trap applies one version up, which is why this now
            // stamps 3 rather than 2.
            "INSERT INTO themes (kind, name, tokens_json, is_builtin, tokens_version, created_at, updated_at) "
            "VALUES (?, ?, ?, 0, 3, ?, ?)")))
        , updateTheme(conn.prepare(QStringLiteral(
            // Stamp tokens_version = 3 on every write so an edited row is never
            // left behind and re-migrated (clobbered) next launch.
            "UPDATE themes SET name = ?, tokens_json = ?, tokens_version = 3, updated_at = ? WHERE id = ?")))
        , deleteTheme(conn.prepare(QStringLiteral(
            "DELETE FROM themes WHERE id = ? AND is_builtin = 0")))
        , selectFirstBuiltinOfKind(conn.prepare(QStringLiteral(
            "SELECT id, kind, name, tokens_json, is_builtin FROM themes "
            "WHERE kind = ? AND is_builtin = 1 ORDER BY id LIMIT 1")))
        , getKv(conn.prepare(QStringLiteral(
            "SELECT value FROM kv WHERE key = ?")))
        , setKv(conn.prepare(QStringLiteral(
            "INSERT INTO kv (key, value) VALUES (?, ?) "
            "ON CONFLICT(key) DO UPDATE SET value = excluded.value")))
        , selectV1Rows(conn.prepare(QStringLiteral(
            "SELECT id, kind, tokens_json FROM themes WHERE tokens_version < 2")))
        , updateRowToV2(conn.prepare(QStringLiteral(
            "UPDATE themes SET tokens_json = ?, tokens_version = 2, updated_at = ? "
            "WHERE id = ?")))
        , selectV2Rows(conn.prepare(QStringLiteral(
            "SELECT id, tokens_json FROM themes WHERE tokens_version < 3")))
        , updateRowToV3(conn.prepare(QStringLiteral(
            // updated_at is deliberately NOT touched here. A format upgrade
            // is not an edit the operator made, and bumping it would reshuffle
            // every "recently edited" ordering on the first launch after an
            // update, for no change they would recognise.
            "UPDATE themes SET tokens_json = ?, tokens_version = 3 WHERE id = ?")))
        , countByKindName(conn.prepare(QStringLiteral(
            "SELECT COUNT(*) FROM themes WHERE kind = ? AND name = ?")))
        , selectIsBuiltin(conn.prepare(QStringLiteral(
            "SELECT is_builtin FROM themes WHERE id = ?")))
    {}

    Theme readRow(db::Statement& s)
    {
        Theme t;
        t.id        = s.columnInt64(0);
        t.kind      = s.columnText (1);
        t.name      = s.columnText (2);
        t.tokens    = parseTokens(s.columnText(3));
        t.isBuiltin = s.columnInt  (4) != 0;
        return t;
    }

    // Rewrites every row with tokens_version < 2 into v2 node-based JSON.
    // Wrapped in a single transaction; a failure mid-batch rolls back so we
    // don't get a half-migrated themes table.
    void migrateRowsToV2()
    {
        QList<std::tuple<qint64, QString, QString>> rows;  // id, kind, oldJson
        try {
            auto& sel = selectV1Rows;
            sel.reset();
            while (sel.step()) {
                rows.append({ sel.columnInt64(0), sel.columnText(1), sel.columnText(2) });
            }
        } catch (const db::Error& e) {
            qWarning().noquote() << "ThemeService::migrateRowsToV2(): SELECT failed —" << e.message();
            return;
        }
        if (rows.isEmpty()) return;

        try {
            db::Transaction tx(conn);
            const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
            for (const auto& [id, kind, oldJson] : rows) {
                const QVariantMap parsed = parseTokens(oldJson);

                // Idempotency guard: a row can carry tokens_version < 2 while
                // its JSON is ALREADY the v2 node shape — anything written
                // before tokens_version got stamped on INSERT/UPDATE inherited
                // the column's DEFAULT 1. Running buildV2FromV1 over v2 JSON
                // reads absent background/text/layout keys and collapses the
                // theme to a blank default. So only genuinely-v1 JSON is
                // rewritten; already-v2 rows are merely re-tagged.
                const bool alreadyV2 =
                    parsed.value(QStringLiteral("version")).toInt() >= 2
                    || parsed.contains(QStringLiteral("nodes"));
                const QString json = alreadyV2
                    ? oldJson
                    : serializeTokens(buildV2FromV1(kind, parsed));

                auto& upd = updateRowToV2;
                upd.reset();
                upd.bind(1, json);
                upd.bind(2, nowMs);
                upd.bind(3, id);
                upd.step();
            }
            tx.commit();
            qInfo().noquote() << "ThemeService: migrated" << rows.size()
                              << "themes from tokens v1 -> v2";
        } catch (const db::Error& e) {
            qWarning().noquote() << "ThemeService::migrateRowsToV2(): tx failed —" << e.message();
        }
    }

    // Rewrites every row with tokens_version < 3 into the layouts shape.
    // Runs AFTER migrateRowsToV2, so a v1 row arrives here already wrapped
    // to v2 and is upgraded the rest of the way in the same launch.
    //
    // Purely structural: a v2 theme's single `nodes` array becomes one
    // default layout holding exactly those nodes, so every existing theme —
    // built-in, user-edited or imported — renders byte-identically after the
    // upgrade. The design only gains siblings when somebody adds one.
    void migrateRowsToV3()
    {
        QList<std::pair<qint64, QString>> rows;   // id, oldJson
        try {
            auto& sel = selectV2Rows;
            sel.reset();
            while (sel.step()) rows.append({ sel.columnInt64(0), sel.columnText(1) });
        } catch (const db::Error& e) {
            qWarning().noquote() << "ThemeService::migrateRowsToV3(): SELECT failed —" << e.message();
            return;
        }
        if (rows.isEmpty()) return;

        try {
            db::Transaction tx(conn);
            for (const auto& [id, oldJson] : rows) {
                // tokens::upgradeToV3 carries its own idempotency guard, so a
                // row whose JSON already holds layouts while its column lagged
                // is merely re-tagged rather than wrapped a second time.
                const QString json =
                    serializeTokens(tokens::upgradeToV3(parseTokens(oldJson)));
                auto& upd = updateRowToV3;
                upd.reset();
                upd.bind(1, json);
                upd.bind(2, id);
                upd.step();
            }
            tx.commit();
            qInfo().noquote() << "ThemeService: migrated" << rows.size()
                              << "themes from tokens v2 -> v3";
        } catch (const db::Error& e) {
            qWarning().noquote() << "ThemeService::migrateRowsToV3(): tx failed —" << e.message();
        }
    }
};

ThemeService::ThemeService(QObject* parent)
    : QObject(parent)
{
    try {
        m_impl = std::make_unique<Impl>(db::DbPaths::appDbPath());
        // Lazy token rewrites, oldest first. v1 -> v2 runs after the V003
        // SQL migration bumps user_version + adds tokens_version (defaulted
        // to 1); v2 -> v3 then wraps every theme's nodes into a single
        // default layout. Ordering matters: a v1 row must reach v2 before
        // the v3 pass reads it, and both are idempotent so a partially
        // migrated database converges on the next launch.
        m_impl->migrateRowsToV2();
        m_impl->migrateRowsToV3();
    } catch (const db::Error& e) {
        qCritical().noquote() << "ThemeService: failed to open DB —" << e.message();
    }
}

ThemeService::~ThemeService()
{
    // A background export only reads files and writes its own zip, but it
    // must not outlive the process teardown half way: stop it and wait.
    if (m_exportCancel) m_exportCancel->store(true);
    if (m_exportTask.isValid()) m_exportTask.waitForFinished();
}

void ThemeService::invalidateCache()
{
    if (m_impl) m_impl->cachedAll.reset();
    emit allThemesChanged();
}

QList<Theme> ThemeService::allThemes()
{
    if (!m_impl) return {};
    if (m_impl->cachedAll) return *m_impl->cachedAll;

    QList<Theme> out;
    try {
        auto& stmt = m_impl->selectAll;
        stmt.reset();
        while (stmt.step()) out.append(m_impl->readRow(stmt));
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::allThemes():" << e.message();
    }
    m_impl->cachedAll = out;
    return out;
}

Theme ThemeService::theme(qint64 id)
{
    Theme t;
    if (!m_impl) return t;
    try {
        auto& stmt = m_impl->selectById;
        stmt.reset();
        stmt.bind(1, id);
        if (stmt.step()) t = m_impl->readRow(stmt);
        stmt.reset();   // close cursor: an open SELECT pins this connection's
                        // WAL snapshot, silently failing the next update() write
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::theme():" << e.message();
    }
    return t;
}

Theme ThemeService::defaultFor(QString kind)
{
    Theme t;
    if (!m_impl) return t;
    try {
        // 1. Look up user-set default in kv.
        const QString kvKey = QStringLiteral("default_%1_theme_id").arg(kind);
        auto& kv = m_impl->getKv;
        kv.reset();
        kv.bind(1, kvKey);
        qint64 wantId = 0;
        bool   haveId = false;
        if (kv.step()) {
            bool ok = false;
            const qint64 id = kv.columnText(0).toLongLong(&ok);
            if (ok) { wantId = id; haveId = true; }
        }
        kv.reset();   // close cursor before theme()'s query / the early return
        if (haveId) {
            t = theme(wantId);
            if (t.id != 0 && t.kind == kind) return t;
        }
        // 2. Fall back to first built-in of this kind.
        auto& fallback = m_impl->selectFirstBuiltinOfKind;
        fallback.reset();
        fallback.bind(1, kind);
        if (fallback.step()) t = m_impl->readRow(fallback);
        fallback.reset();   // release read txn
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::defaultFor():" << e.message();
    }
    return t;
}

void ThemeService::setDefaultFor(QString kind, qint64 themeId)
{
    if (!m_impl) return;
    try {
        const QString kvKey = QStringLiteral("default_%1_theme_id").arg(kind);
        auto& stmt = m_impl->setKv;
        stmt.reset();
        stmt.bind(1, kvKey);
        stmt.bind(2, QString::number(themeId));
        stmt.step();
        emit defaultsChanged();
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::setDefaultFor():" << e.message();
    }
}

qint64 ThemeService::create(QString kind, QString name, QVariantMap tokens)
{
    if (!m_impl) return 0;
    try {
        // Normalise BEFORE validating and before the INSERT stamps
        // tokens_version = 3. Callers legitimately hand us v2 tokens — a
        // hand-authored JSON theme, a .craterheme exported by an older
        // build — and writing those under a v3 stamp would leave a row the
        // migration pass never revisits. upgradeToV3 is idempotent, so
        // already-v3 tokens pass through untouched.
        tokens = tokens::upgradeToV3(tokens);
        const QStringList errs = validateTokensV3(tokens);
        if (!errs.isEmpty()) {
            qWarning().noquote() << "ThemeService::create(): validation failed:"
                                 << errs.join(QStringLiteral("; "));
            return 0;
        }
        const qint64 nowMs = QDateTime::currentMSecsSinceEpoch();
        auto& stmt = m_impl->insertTheme;
        stmt.reset();
        stmt.bind(1, kind);
        stmt.bind(2, name);
        stmt.bind(3, serializeTokens(tokens));
        stmt.bind(4, nowMs);
        stmt.bind(5, nowMs);
        stmt.step();
        const qint64 id = m_impl->conn.lastInsertRowId();
        invalidateCache();
        return id;
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::create():" << e.message();
        return 0;
    }
}

void ThemeService::update(qint64 id, QString name, QVariantMap tokens)
{
    if (!m_impl) return;
    try {
        // Built-in protection: duplicate-then-edit, never edit in place. The
        // V001 seed rows are the contract for "what ships out of the box";
        // letting users mutate them silently breaks that contract.
        auto& isB = m_impl->selectIsBuiltin;
        isB.reset();
        isB.bind(1, id);
        const bool isBuiltin = isB.step() && isB.columnInt(0) != 0;
        isB.reset();   // close cursor: this probe runs right before the UPDATE
                       // write below. Left open, it pins this connection's WAL
                       // snapshot and the UPDATE fails with SQLITE_BUSY (517) —
                       // the silent cause of lost theme edits (e.g. video bg).
        if (isBuiltin) {
            qWarning().noquote() << "ThemeService::update(): refusing to edit built-in theme id="
                                 << id << "— duplicate it first";
            return;
        }

        // Same normalisation as create(): the UPDATE stamps
        // tokens_version = 3, so what it writes has to actually be v3.
        tokens = tokens::upgradeToV3(tokens);
        const QStringList errs = validateTokensV3(tokens);
        if (!errs.isEmpty()) {
            qWarning().noquote() << "ThemeService::update(): validation failed:"
                                 << errs.join(QStringLiteral("; "));
            return;
        }

        auto& stmt = m_impl->updateTheme;
        stmt.reset();
        stmt.bind(1, name);
        stmt.bind(2, serializeTokens(tokens));
        stmt.bind(3, QDateTime::currentMSecsSinceEpoch());
        stmt.bind(4, id);
        stmt.step();
        invalidateCache();
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::update():" << e.message();
    }
}

void ThemeService::destroy(qint64 id)
{
    if (!m_impl) return;
    try {
        auto& stmt = m_impl->deleteTheme;
        stmt.reset();
        stmt.bind(1, id);
        stmt.step();
        if (m_impl->conn.changes() > 0) invalidateCache();
    } catch (const db::Error& e) {
        qWarning().noquote() << "ThemeService::destroy():" << e.message();
    }
}

QStringList ThemeService::validateTokens(QVariantMap tokens)
{
    return validateThemeTokens(tokens);
}

QStringList ThemeService::validateThemeTokens(const QVariantMap& tokens)
{
    // Dispatch on shape, not only on the declared version: a theme whose
    // JSON carries `layouts` is v3 regardless of what its version field
    // says, and validating it as v2 would report the useless "nodes must be
    // a non-empty array" instead of the real problem.
    const bool looksV3 = tokens.value(QStringLiteral("version")).toInt() >= 3
                      || tokens.contains(QStringLiteral("layouts"));
    return looksV3 ? validateTokensV3(tokens) : validateTokensV2(tokens);
}

// ── Layout wrappers (tokens v3) ────────────────────────────────────────
// Delegation only — see crater/ThemeTokens.h for the model and the reason
// each of these behaves the way it does.

QVariantList ThemeService::themeLayouts(QVariantMap tokens)
{
    return tokens::layoutsOf(tokens);
}

QVariantList ThemeService::layoutNodes(QVariantMap tokens, QString layoutId,
                                       qint64 slideMediaId, qint64 backgroundMediaId)
{
    return tokens::layoutNodes(tokens, layoutId, slideMediaId, backgroundMediaId);
}

QVariantMap ThemeService::layoutSlots(QVariantMap tokens, QString layoutId)
{
    return tokens::layoutSlotsFor(tokens, layoutId);
}

bool ThemeService::hasLayout(QVariantMap tokens, QString layoutId)
{
    return tokens::hasLayout(tokens, layoutId);
}

QStringList ThemeService::standardLayoutIds(QString kind)
{
    return tokens::standardLayoutIds(kind);
}

QString ThemeService::defaultLayoutName(QString layoutId)
{
    return tokens::defaultLayoutName(layoutId);
}

// ═══════════════════════════════════════════════════════════════════════
// Bundle (.craterheme v2) — export and import
// ═══════════════════════════════════════════════════════════════════════
//
// On-disk layout and rationale: ARCHITECTURE.md §10.
//
// One key invariant: the RUNTIME token shape never changes.
//   • On disk in the bundle:  data.mediaRef = "<sha256>",
//                             style.fontRef  = "<sha256>" (sibling of fontFamily)
//   • In the DB at runtime:   data.mediaId  = <qint64>,
//                             style.fontFamily = "Inter"   (no fontRef)
// The import path rewrites refs -> local ids before insert, so QML and
// the renderer code never see mediaRef/fontRef. See §10.6 — this is the
// load-bearing decision that keeps the bundle complexity out of the hot
// rendering path.

namespace {

constexpr int kBundleFormatVersion = 2;

// Builds a unique theme name within (kind, name) by appending " (Import)",
// " (Import 2)", … until no row matches.
QString resolveImportName(db::Statement& countStmt, const QString& kind, const QString& base)
{
    const auto exists = [&](const QString& n) -> bool {
        countStmt.reset();
        countStmt.bind(1, kind);
        countStmt.bind(2, n);
        const bool found = countStmt.step() && countStmt.columnInt(0) > 0;
        countStmt.reset();   // close cursor before the create() INSERT that follows
        return found;
    };
    if (!exists(base)) return base;
    const QString withTag = base + QStringLiteral(" (Import)");
    if (!exists(withTag)) return withTag;
    for (int i = 2; i < 1000; ++i) {
        const QString candidate = QStringLiteral("%1 (Import %2)").arg(base).arg(i);
        if (!exists(candidate)) return candidate;
    }
    return base + QStringLiteral(" (Import)");
}

QString sha256Hex(QByteArrayView bytes)
{
    return QString::fromLatin1(QCryptographicHash::hash(
        QByteArray::fromRawData(bytes.data(), bytes.size()),
        QCryptographicHash::Sha256).toHex());
}

// ── Node traversal across layouts ──────────────────────────────────────
// A v3 theme holds its nodes inside `layouts[].nodes` rather than one
// top-level `nodes` array, and four functions below walk every node to
// collect or rewrite asset references. Routing all four through these two
// helpers is what keeps a later layout from being silently skipped — the
// failure mode being a bundle that exports cleanly and imports with the
// pictures missing from every design except the first.
//
// Both accept a v2 map as well, via tokens::layoutsOf.

// Every node in the theme, flattened across every layout. Read-only uses.
QVariantList allNodesOf(const QVariantMap& tokens)
{
    QVariantList out;
    const QVariantList layouts = tokens::layoutsOf(tokens);
    for (const QVariant& lv : layouts)
        out += lv.toMap().value(QStringLiteral("nodes")).toList();
    return out;
}

// A copy of `tokens` with `fn` applied to every node of every layout.
// Normalises to v3 on the way through, so an older bundle's tokens come
// back in the current shape rather than keeping a stale top-level `nodes`
// array alongside the rewritten layouts.
template <typename F>
QVariantMap mapNodesOf(const QVariantMap& tokens, F&& fn)
{
    QVariantMap out = tokens::upgradeToV3(tokens);
    QVariantList layouts = out.value(QStringLiteral("layouts")).toList();
    for (int li = 0; li < layouts.size(); ++li) {
        QVariantMap  layout = layouts[li].toMap();
        QVariantList nodes  = layout.value(QStringLiteral("nodes")).toList();
        for (int i = 0; i < nodes.size(); ++i) nodes[i] = fn(nodes[i].toMap());
        layout[QStringLiteral("nodes")] = nodes;
        layouts[li] = layout;
    }
    out[QStringLiteral("layouts")] = layouts;
    return out;
}

// Collects every numeric mediaId that container nodes refer to, across
// every layout. Skips nulls and zeros (the "no media" sentinel).
QSet<qint64> collectMediaIds(const QVariantMap& tokens)
{
    QSet<qint64> out;
    const QVariantList nodes = allNodesOf(tokens);
    for (const QVariant& n : nodes) {
        const QVariantMap node = n.toMap();
        if (node.value(QStringLiteral("kind")).toString() != QLatin1String("container")) continue;
        const QVariantMap data = node.value(QStringLiteral("data")).toMap();
        const QVariant idVar = data.value(QStringLiteral("mediaId"));
        if (!idVar.isValid() || idVar.isNull()) continue;
        bool ok = false;
        const qint64 id = idVar.toLongLong(&ok);
        if (ok && id > 0) out.insert(id);
    }
    return out;
}

// Walks tokens.nodes and collects every fontFamily a text node references.
// Empty strings are skipped (text without an explicit family falls back to
// the app default).
QSet<QString> collectFontFamilies(const QVariantMap& tokens)
{
    QSet<QString> out;
    const QVariantList nodes = allNodesOf(tokens);
    for (const QVariant& n : nodes) {
        const QVariantMap node = n.toMap();
        if (node.value(QStringLiteral("kind")).toString() != QLatin1String("text")) continue;
        const QVariantMap style = node.value(QStringLiteral("style")).toMap();
        const QString fam = style.value(QStringLiteral("fontFamily")).toString().trimmed();
        if (!fam.isEmpty()) out.insert(fam);
    }
    return out;
}

// Returns a deep-rewritten copy of `tokens` for ON-DISK export:
//   • container.data.mediaId N        ->  container.data.mediaRef "<hash>"
//                                         (existing mediaId removed)
//   • text.style fontFamily "Inter"   ->  unchanged, but style.fontRef "<hash>"
//                                         is added when the family is bundled
QVariantMap rewriteTokensForExport(const QVariantMap& tokens,
                                   const QHash<qint64, QString>& mediaIdToHash,
                                   const QHash<QString, QString>& fontFamilyToHash)
{
    return mapNodesOf(tokens, [&](QVariantMap node) {
        const QString kind = node.value(QStringLiteral("kind")).toString();
        if (kind == QLatin1String("container")) {
            QVariantMap data = node.value(QStringLiteral("data")).toMap();
            const QVariant idVar = data.value(QStringLiteral("mediaId"));
            bool ok = false;
            const qint64 id = idVar.toLongLong(&ok);
            if (ok && id > 0) {
                const auto it = mediaIdToHash.constFind(id);
                if (it != mediaIdToHash.constEnd()) {
                    data.remove(QStringLiteral("mediaId"));
                    data[QStringLiteral("mediaRef")] = it.value();
                } else {
                    // Stale reference — the row was deleted before export.
                    // We must NOT ship our local id in the bundle: on the
                    // importing machine, that integer would be interpreted
                    // as one of THEIR media rows (a number that might
                    // happen to exist and point at totally unrelated
                    // bytes). Nulling it is the only safe value.
                    data[QStringLiteral("mediaId")] = QVariant::fromValue(nullptr);
                }
            }
            node[QStringLiteral("data")] = data;
        } else if (kind == QLatin1String("text")) {
            QVariantMap style = node.value(QStringLiteral("style")).toMap();
            const QString fam = style.value(QStringLiteral("fontFamily")).toString().trimmed();
            if (!fam.isEmpty()) {
                const auto it = fontFamilyToHash.constFind(fam);
                if (it != fontFamilyToHash.constEnd()) {
                    style[QStringLiteral("fontRef")] = it.value();
                }
            }
            node[QStringLiteral("style")] = style;
        }
        return node;
    });
}

// Returns a deep-rewritten copy of `tokens` for IMPORT into the live DB:
//   • container.data.mediaRef "<hash>"  ->  container.data.mediaId (resolved id)
//                                            or mediaId = null on miss
//   • text.style.fontRef "<hash>"        ->  removed (a hash is meaningless
//                                            at runtime); fontFamily stays
//
// The hash maps come from the bundle import — mediaRefs that fail to
// import won't be in `hashToMediaId`, and the corresponding mediaId is
// set to null. Per-asset failures are accumulated as warnings outside
// this function (see importThemeFile).
QVariantMap rewriteTokensForImport(const QVariantMap& tokens,
                                   const QHash<QString, qint64>& hashToMediaId)
{
    return mapNodesOf(tokens, [&](QVariantMap node) {
        const QString kind = node.value(QStringLiteral("kind")).toString();
        if (kind == QLatin1String("container")) {
            QVariantMap data = node.value(QStringLiteral("data")).toMap();
            if (data.contains(QStringLiteral("mediaRef"))) {
                const QString hash = data.value(QStringLiteral("mediaRef")).toString();
                data.remove(QStringLiteral("mediaRef"));
                const auto it = hashToMediaId.constFind(hash);
                if (it != hashToMediaId.constEnd()) {
                    data[QStringLiteral("mediaId")] = QVariant(it.value());
                } else {
                    // Bundled media failed to import — leave nodes pointing
                    // at no media, exactly the "Background" container's
                    // default state when nothing has been picked.
                    data[QStringLiteral("mediaId")] = QVariant::fromValue(nullptr);
                }
            }
            node[QStringLiteral("data")] = data;
        } else if (kind == QLatin1String("text")) {
            QVariantMap style = node.value(QStringLiteral("style")).toMap();
            // fontRef is purely an on-disk hint — strip it for runtime.
            // The fontFamily string was preserved alongside it at export,
            // so font resolution at render time works the usual way
            // (registered via FontService at startup, or system-installed).
            style.remove(QStringLiteral("fontRef"));
            node[QStringLiteral("style")] = style;
        }
        return node;
    });
}

// QFile::readAll() wrapper that handles open-failure with a populated
// QString error rather than the caller having to interpret an empty
// QByteArray.
std::optional<QByteArray> readWholeFile(const QString& path, QString* outReason)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        if (outReason) *outReason = f.errorString();
        return std::nullopt;
    }
    QByteArray bytes = f.readAll();
    if (f.error() != QFileDevice::NoError) {
        if (outReason) *outReason = f.errorString();
        return std::nullopt;
    }
    return bytes;
}

}  // namespace

void ThemeService::setMediaService(MediaService* media) { m_media = media; }
void ThemeService::setFontService(FontService* font)    { m_fonts = font;  }

QString ThemeService::lastImportError() const { return m_lastImportError; }
QString ThemeService::lastExportError() const { return m_lastExportError; }

QVariantMap ThemeService::resolveExportPlan(qint64 id)
{
    const Theme t = theme(id);
    if (t.id == 0) return {};

    QVariantMap plan;
    plan[QStringLiteral("themeName")]  = t.name;
    plan[QStringLiteral("themeKind")]  = t.kind;
    plan[QStringLiteral("appVersion")] = versionString();

    // Media: every referenced row that still resolves becomes a bundle
    // candidate. We don't surface per-item opt-out in v1 (operator-owned
    // media isn't license-constrained the way fonts are — §10.3).
    QVariantList mediaList;
    if (m_media) {
        for (qint64 mid : collectMediaIds(t.tokens)) {
            const MediaItem item = m_media->byId(mid);
            if (item.id == 0) continue;
            const QFileInfo info(item.path);
            QVariantMap entry;
            entry[QStringLiteral("mediaId")]    = mid;
            entry[QStringLiteral("title")]      = item.title;
            entry[QStringLiteral("sourcePath")] = item.path;
            entry[QStringLiteral("sizeBytes")]  = info.size();
            entry[QStringLiteral("type")]       = item.type;
            mediaList.append(entry);
        }
    }
    plan[QStringLiteral("media")] = mediaList;

    // Fonts: split into bundleable (FontService knows a file path for
    // the family) vs systemOnly (we'll record the family name but ship
    // no bytes; importer's machine has to have it installed).
    QVariantList bundleable;
    QStringList  systemOnly;
    const QSet<QString> families = collectFontFamilies(t.tokens);
    for (const QString& fam : families) {
        QString path = m_fonts ? m_fonts->filePathForFamily(fam) : QString();
        if (path.isEmpty()) {
            systemOnly.append(fam);
            continue;
        }
        const QFileInfo info(path);
        QVariantMap entry;
        entry[QStringLiteral("family")]     = fam;
        entry[QStringLiteral("sourcePath")] = path;
        entry[QStringLiteral("sizeBytes")]  = info.size();
        bundleable.append(entry);
    }
    QVariantMap fonts;
    fonts[QStringLiteral("bundleable")] = bundleable;
    fonts[QStringLiteral("systemOnly")] = systemOnly;
    plan[QStringLiteral("fonts")] = fonts;

    return plan;
}

namespace {

// One file a theme export bundles: a media item or a font.
struct ExportAsset
{
    QString path;
    qint64  mediaId = 0;   // media only
    QString type;          // media only: image / video / pdf
    QString family;        // fonts only
};

// Everything a theme export needs, resolved on the thread that owns the
// services. writeThemeBundle() reads only this and the files it names, so it
// can run on a worker thread.
struct ThemeExportJob
{
    qint64             themeId = 0;
    QString            name;
    QString            kind;
    QVariantMap        tokens;
    QList<ExportAsset> media;
    QList<ExportAsset> fonts;
};

// fraction 0..1 across the whole export. Return false to cancel.
using ExportProgressFn = std::function<bool(double fraction, const QString& stage)>;

std::optional<ThemeExportJob> prepareThemeExport(const Theme&        t,
                                                 MediaService*       media,
                                                 FontService*        fonts,
                                                 const QStringList&  excludedFontFamilies,
                                                 QString*            error)
{
    ThemeExportJob job;
    job.themeId = t.id;
    job.name    = t.name;
    job.kind    = t.kind;
    job.tokens  = t.tokens;

    const QSet<qint64> mediaIds = collectMediaIds(t.tokens);
    if (!media && !mediaIds.isEmpty()) {
        *error = QStringLiteral("Theme references media but MediaService is not wired");
        return std::nullopt;
    }
    for (qint64 mid : mediaIds) {
        const MediaItem item = media->byId(mid);
        // Stale reference: skipped. The token rewriter leaves the original
        // mediaId in place and the importer nulls it out on miss (§10.4).
        if (item.id == 0) continue;
        job.media.append(ExportAsset{ item.path, mid, item.type, {} });
    }

    if (fonts) {
        const QSet<QString> excluded(excludedFontFamilies.begin(), excludedFontFamilies.end());
        for (const QString& fam : collectFontFamilies(t.tokens)) {
            if (excluded.contains(fam)) continue;
            const QString src = fonts->filePathForFamily(fam);
            if (src.isEmpty()) continue;   // system-only, not bundleable
            job.fonts.append(ExportAsset{ src, 0, {}, fam });
        }
    }
    return job;
}

// SHA-256 of a file, read in chunks so a large video never sits in memory.
// `onBytes` hears each chunk's size and may return false to stop.
std::optional<QString> hashFile(const QString& path, QString* reason,
                                const std::function<bool(qint64)>& onBytes, bool* stopped)
{
    QFile f(path);
    if (!f.open(QIODevice::ReadOnly)) {
        *reason = f.errorString();
        return std::nullopt;
    }
    QCryptographicHash hash(QCryptographicHash::Sha256);
    constexpr qint64 kChunk = 1 << 20;
    while (!f.atEnd()) {
        const QByteArray buf = f.read(kChunk);
        if (f.error() != QFileDevice::NoError) {
            *reason = f.errorString();
            return std::nullopt;
        }
        hash.addData(buf);
        if (!onBytes(buf.size())) {
            *stopped = true;
            return std::nullopt;
        }
    }
    return QString::fromLatin1(hash.result().toHex());
}

// Writes the .craterheme v2 bundle for `job` to `filePath`. Each file is
// read twice: once to hash it (the bundle is content-addressed) and once
// to copy it in, streamed both times. Progress counts both passes. The zip
// is staged and only renamed into place on success, so a failure or a
// cancel leaves no file behind.
bool writeThemeBundle(const ThemeExportJob&   job,
                      const QString&          filePath,
                      const ExportProgressFn& progress,
                      QString*                error,
                      bool*                   cancelled)
{
    *cancelled = false;
    const auto stop = [&] {
        *cancelled = true;
        *error = QStringLiteral("Export cancelled");
        return false;
    };

    qint64 total = 0;
    for (const ExportAsset& a : job.media) total += QFileInfo(a.path).size();
    for (const ExportAsset& a : job.fonts) total += QFileInfo(a.path).size();
    const double units = double(qMax<qint64>(1, 2 * total));
    qint64 done = 0;
    const auto report = [&](qint64 extra, const QString& stage) {
        return !progress || progress(qMin(1.0, double(done + extra) / units), stage);
    };
    if (!report(0, QStringLiteral("Preparing"))) return stop();

    // Hash every file. Identical files (the same picture used twice) ship
    // once.
    struct Packed { QString hash; QString path; QString entry; };
    QHash<qint64, QString>  mediaIdToHash;
    QHash<QString, QString> fontFamilyToHash;
    QList<Packed>           packed;
    QSet<QString>           seen;
    QJsonArray              mediaManifest;
    QJsonArray              fontManifest;

    const auto hashAsset = [&](const ExportAsset& a, const QString& stage) -> std::optional<QString> {
        QString reason;
        bool stopped = false;
        auto h = hashFile(a.path, &reason, [&](qint64 n) {
            done += n;
            return report(0, stage);
        }, &stopped);
        if (stopped) return std::nullopt;
        if (!h) {
            qWarning().noquote() << "exportTheme: skipping" << a.path << "-" << reason;
            return QString();
        }
        return h;
    };

    for (const ExportAsset& a : job.media) {
        const auto h = hashAsset(a, QStringLiteral("Reading media"));
        if (!h) return stop();
        if (h->isEmpty()) continue;
        mediaIdToHash.insert(a.mediaId, *h);
        if (seen.contains(*h)) continue;
        seen.insert(*h);
        const QString ext = QFileInfo(a.path).suffix().toLower();
        packed.append(Packed{ *h, a.path, ext.isEmpty() ? QStringLiteral("media/%1").arg(*h)
                                                        : QStringLiteral("media/%1.%2").arg(*h, ext) });
        QJsonObject m;
        m[QStringLiteral("hash")]             = *h;
        m[QStringLiteral("originalFilename")] = QFileInfo(a.path).fileName();
        m[QStringLiteral("bytes")]            = QFileInfo(a.path).size();
        m[QStringLiteral("originalMediaId")]  = a.mediaId;
        m[QStringLiteral("type")]             = a.type;
        mediaManifest.append(m);
    }
    for (const ExportAsset& a : job.fonts) {
        const auto h = hashAsset(a, QStringLiteral("Reading fonts"));
        if (!h) return stop();
        if (h->isEmpty()) continue;
        fontFamilyToHash.insert(a.family, *h);
        if (seen.contains(*h)) continue;
        seen.insert(*h);
        // FontService only ever stores .ttf or .otf, so the suffix is kept.
        const QString ext = QFileInfo(a.path).suffix().toLower();
        packed.append(Packed{ *h, a.path, ext.isEmpty() ? QStringLiteral("fonts/%1").arg(*h)
                                                        : QStringLiteral("fonts/%1.%2").arg(*h, ext) });
        QJsonObject f;
        f[QStringLiteral("hash")]   = *h;
        f[QStringLiteral("family")] = a.family;
        f[QStringLiteral("bytes")]  = QFileInfo(a.path).size();
        fontManifest.append(f);
    }

    // theme.json with media ids and font families swapped for hashes.
    const QVariantMap rewritten = rewriteTokensForExport(job.tokens, mediaIdToHash, fontFamilyToHash);
    const QByteArray themeJson = QJsonDocument(QJsonObject::fromVariantMap(rewritten))
                                     .toJson(QJsonDocument::Indented);

    QJsonObject manifest;
    manifest[QStringLiteral("kind")]          = QStringLiteral("craterheme");
    manifest[QStringLiteral("formatVersion")] = kBundleFormatVersion;
    manifest[QStringLiteral("themeKind")]     = job.kind;
    manifest[QStringLiteral("name")]          = job.name;
    manifest[QStringLiteral("exportedAt")]    = QDateTime::currentMSecsSinceEpoch();
    manifest[QStringLiteral("appVersion")]    = versionString();
    manifest[QStringLiteral("media")]         = mediaManifest;
    manifest[QStringLiteral("fonts")]         = fontManifest;
    const QByteArray manifestJson = QJsonDocument(manifest).toJson(QJsonDocument::Indented);

    // Write the zip (atomic via QSaveFile inside ZipWriter).
    bundle::ZipWriter zip(filePath);
    if (!zip.isOpen()) {
        *error = zip.errorString();
        return false;
    }
    if (!zip.addEntry(QStringLiteral("manifest.json"), manifestJson)
        || !zip.addEntry(QStringLiteral("theme.json"), themeJson)) {
        *error = zip.errorString();
        return false;
    }
    for (const Packed& p : packed) {
        bool userStop = false;
        const bool ok = zip.addFile(p.entry, p.path, [&](qint64 copied) {
            if (report(copied, QStringLiteral("Writing the theme file"))) return true;
            userStop = true;
            return false;
        });
        if (userStop) return stop();
        if (!ok) {
            *error = zip.errorString();
            return false;
        }
        done += QFileInfo(p.path).size();
    }
    if (!zip.commit()) {
        *error = zip.errorString();
        return false;
    }
    report(0, QStringLiteral("Done"));

    qInfo().noquote() << "ThemeService: exported theme" << job.themeId << "("
                      << job.name << ") to" << filePath
                      << "- bundled" << mediaManifest.size() << "media,"
                      << fontManifest.size() << "fonts";
    return true;
}

}  // namespace

bool ThemeService::exportTheme(qint64       id,
                               QString      filePath,
                               QStringList  excludedFontFamilies)
{
    m_lastExportError.clear();
    const Theme t = theme(id);
    if (t.id == 0) {
        m_lastExportError = QStringLiteral("No theme with id %1").arg(id);
        return false;
    }
    const auto job = prepareThemeExport(t, m_media, m_fonts, excludedFontFamilies, &m_lastExportError);
    if (!job) return false;
    bool cancelled = false;
    return writeThemeBundle(*job, filePath, {}, &m_lastExportError, &cancelled);
}

bool ThemeService::exportThemeAsync(qint64      id,
                                    QString     filePath,
                                    QStringList excludedFontFamilies)
{
    m_lastExportError.clear();
    if (m_exportBusy) {
        m_lastExportError = QStringLiteral("Another theme export is still running.");
        return false;
    }
    const Theme t = theme(id);
    if (t.id == 0) {
        m_lastExportError = QStringLiteral("No theme with id %1").arg(id);
        return false;
    }
    // Resolve paths here, on the thread that owns MediaService and
    // FontService. The worker only reads plain data and files.
    const auto job = prepareThemeExport(t, m_media, m_fonts, excludedFontFamilies, &m_lastExportError);
    if (!job) return false;

    m_exportCancel = std::make_shared<std::atomic<bool>>(false);
    m_exportBusy = true;
    m_exportProgress = 0;
    m_exportProgressText = QStringLiteral("Preparing");
    emit exportBusyChanged();
    emit exportProgressChanged();

    // Progress reaches the service through queued calls, at most once per
    // half percent or stage change, so a large video does not flood the
    // event loop.
    struct Throttle { int step = -1; QString stage; };
    auto throttle = std::make_shared<Throttle>();
    auto cancel = m_exportCancel;
    QPointer<ThemeService> self(this);
    const ExportProgressFn progress = [self, throttle, cancel](double f, const QString& stage) {
        if (cancel->load()) return false;
        const int step = int(f * 200);
        if (step != throttle->step || stage != throttle->stage) {
            throttle->step = step;
            throttle->stage = stage;
            QMetaObject::invokeMethod(self.data(), [self, f, stage] {
                if (!self || !self->m_exportBusy) return;
                self->m_exportProgress = f;
                self->m_exportProgressText = stage;
                emit self->exportProgressChanged();
            }, Qt::QueuedConnection);
        }
        return true;
    };

    struct Result { bool ok = false; bool cancelled = false; QString error; };
    m_exportTask = QtConcurrent::run([job = *job, filePath, progress]() {
        Result r;
        try {
            r.ok = writeThemeBundle(job, filePath, progress, &r.error, &r.cancelled);
        } catch (const std::exception& e) {
            qWarning() << "ThemeService::exportThemeAsync:" << e.what();
            r.error = QStringLiteral("Could not write the theme file");
        }
        return r;
    }).then(this, [this, filePath](Result r) {
        m_lastExportError = r.ok ? QString() : r.error;
        m_exportBusy = false;
        if (r.ok) {
            m_exportProgress = 1;
            m_exportProgressText = QStringLiteral("Done");
        }
        emit exportProgressChanged();
        emit exportBusyChanged();
        emit exportFinished(r.ok, r.cancelled, r.ok ? QString() : r.error, filePath);
    });
    return true;
}

void ThemeService::cancelExport()
{
    if (m_exportBusy && m_exportCancel) m_exportCancel->store(true);
}

bool    ThemeService::exportBusy() const         { return m_exportBusy; }
qreal   ThemeService::exportProgress() const     { return m_exportProgress; }
QString ThemeService::exportProgressText() const { return m_exportProgressText; }

ThemeImportReport ThemeService::importThemeFile(QString filePath)
{
    ThemeImportReport report;
    m_lastImportError.clear();
    if (!m_impl) {
        report.errorMessage = QStringLiteral("Theme service not available");
        m_lastImportError = report.errorMessage;
        return report;
    }

    // Reject v1 (JSON) outright — per ARCHITECTURE.md §10.2 the format
    // break is deliberate. Sniff the leading bytes: v2 = PK\x03\x04, v1
    // would start with '{' or whitespace. We don't want a maintenance-
    // forever parser fork; the error tells the user how to recover.
    QFile probe(filePath);
    if (!probe.open(QIODevice::ReadOnly)) {
        report.errorMessage = QStringLiteral("Cannot open %1: %2")
                                  .arg(filePath, probe.errorString());
        m_lastImportError = report.errorMessage;
        return report;
    }
    const QByteArray head = probe.read(4);
    probe.close();
    if (head.size() < 4 || head[0] != 'P' || head[1] != 'K'
        || (uint8_t(head[2]) != 0x03) || (uint8_t(head[3]) != 0x04)) {
        report.errorMessage = QStringLiteral(
            "This file was exported by an older version of Crater. "
            "Please re-export from the original installation.");
        m_lastImportError = report.errorMessage;
        return report;
    }

    bundle::ZipReader zip(filePath);
    if (!zip.isOpen()) {
        report.errorMessage = zip.errorString();
        m_lastImportError = report.errorMessage;
        return report;
    }

    // ── Validate manifest ───────────────────────────────────────────────
    const QByteArray manifestBytes = zip.readEntry(QStringLiteral("manifest.json"));
    if (manifestBytes.isEmpty()) {
        report.errorMessage = QStringLiteral("Bundle is missing manifest.json");
        m_lastImportError = report.errorMessage;
        return report;
    }
    QJsonParseError pe{};
    const QJsonDocument manifestDoc = QJsonDocument::fromJson(manifestBytes, &pe);
    if (pe.error != QJsonParseError::NoError || !manifestDoc.isObject()) {
        report.errorMessage = QStringLiteral("manifest.json is not valid JSON: %1")
                                  .arg(pe.errorString());
        m_lastImportError = report.errorMessage;
        return report;
    }
    const QJsonObject manifest = manifestDoc.object();
    if (manifest.value(QStringLiteral("kind")).toString() != QLatin1String("craterheme")) {
        report.errorMessage = QStringLiteral("manifest.json missing craterheme magic header");
        m_lastImportError = report.errorMessage;
        return report;
    }
    if (manifest.value(QStringLiteral("formatVersion")).toInt() != kBundleFormatVersion) {
        report.errorMessage = QStringLiteral(
            "Unsupported formatVersion %1; expected %2")
            .arg(manifest.value(QStringLiteral("formatVersion")).toInt())
            .arg(kBundleFormatVersion);
        m_lastImportError = report.errorMessage;
        return report;
    }
    static const QSet<QString> validKinds{ "song", "scripture", "presentation", "strongs", "overlay" };
    const QString kind = manifest.value(QStringLiteral("themeKind")).toString();
    if (!validKinds.contains(kind)) {
        report.errorMessage = QStringLiteral("Unknown themeKind '%1'").arg(kind);
        m_lastImportError = report.errorMessage;
        return report;
    }

    // ── Read theme.json (the rewritten tokens body) ─────────────────────
    const QByteArray themeBytes = zip.readEntry(QStringLiteral("theme.json"));
    if (themeBytes.isEmpty()) {
        report.errorMessage = QStringLiteral("Bundle is missing theme.json");
        m_lastImportError = report.errorMessage;
        return report;
    }
    const QJsonDocument themeDoc = QJsonDocument::fromJson(themeBytes, &pe);
    if (pe.error != QJsonParseError::NoError || !themeDoc.isObject()) {
        report.errorMessage = QStringLiteral("theme.json is not valid JSON: %1")
                                  .arg(pe.errorString());
        m_lastImportError = report.errorMessage;
        return report;
    }
    QVariantMap onDiskTokens = themeDoc.object().toVariantMap();

    // ── Best-effort media import ────────────────────────────────────────
    // Track every on-disk file we create so a later catastrophic failure
    // (theme INSERT itself) can roll the filesystem back. SQLite gives us
    // atomicity for free; the filesystem does not (ARCHITECTURE.md §10.4).
    QStringList createdFiles;
    const auto rollbackFiles = [&]() {
        for (const QString& p : createdFiles) QFile::remove(p);
    };

    QHash<QString, qint64> hashToMediaId;
    const QJsonArray mediaArr = manifest.value(QStringLiteral("media")).toArray();
    for (const QJsonValue& v : mediaArr) {
        const QJsonObject e = v.toObject();
        const QString hash = e.value(QStringLiteral("hash")).toString();
        const QString origName = e.value(QStringLiteral("originalFilename")).toString();
        const qint64  expected = e.value(QStringLiteral("bytes")).toVariant().toLongLong();
        if (hash.isEmpty()) continue;

        // Locate the entry in the zip — we don't know the extension a
        // priori, so probe the names. Bundle filenames are
        // "media/<hash>.<ext>" or just "media/<hash>" — accept either.
        QString entryName;
        for (const QString& candidate : zip.entryNames()) {
            if (candidate.startsWith(QStringLiteral("media/") + hash)) {
                entryName = candidate;
                break;
            }
        }
        if (entryName.isEmpty()) {
            report.mediaWarnings.append(QStringLiteral(
                "missing media entry for '%1' (hash %2…)").arg(origName, hash.left(8)));
            continue;
        }
        const QByteArray bytes = zip.readEntry(entryName);
        if (bytes.isEmpty()) {
            report.mediaWarnings.append(QStringLiteral(
                "could not read or CRC failed for '%1'").arg(origName));
            continue;
        }
        if (bytes.size() != expected) {
            report.mediaWarnings.append(QStringLiteral(
                "size mismatch for '%1': bundle says %2, got %3")
                .arg(origName).arg(expected).arg(bytes.size()));
            continue;
        }
        if (sha256Hex(bytes) != hash) {
            report.mediaWarnings.append(QStringLiteral(
                "hash mismatch for '%1' (possibly tampered)").arg(origName));
            continue;
        }

        // Extract to a staging file, then route through MediaService so
        // §5.1 boundary validation (magic bytes, size cap, path
        // confinement) runs on the same path it does for normal imports.
        const QString stagingDir =
            QDir(db::DbPaths::importStagingDir())
                .filePath(QUuid::createUuid().toString(QUuid::WithoutBraces));
        QDir().mkpath(stagingDir);
        const QString stagingPath = QDir(stagingDir).filePath(
            origName.isEmpty() ? hash : origName);
        QFile out(stagingPath);
        if (!out.open(QIODevice::WriteOnly)) {
            report.mediaWarnings.append(QStringLiteral(
                "cannot stage '%1': %2").arg(origName, out.errorString()));
            continue;
        }
        out.write(bytes);
        out.close();

        if (!m_media) {
            report.mediaWarnings.append(QStringLiteral(
                "MediaService not wired — skipped '%1'").arg(origName));
            QFile::remove(stagingPath);
            QDir(stagingDir).removeRecursively();
            continue;
        }
        const qint64 newId = m_media->importPathSync(stagingPath);
        QFile::remove(stagingPath);
        QDir(stagingDir).removeRecursively();
        if (newId == 0) {
            report.mediaWarnings.append(QStringLiteral(
                "MediaService refused '%1': %2")
                .arg(origName, m_media->lastImportError()));
            continue;
        }
        hashToMediaId.insert(hash, newId);
        // The new media file lives at <mediaDir>/<filename>; MediaService
        // owns its layout, but the absolute path is recoverable via
        // byId(newId).path. Track it for potential rollback.
        const MediaItem mi = m_media->byId(newId);
        if (!mi.path.isEmpty()) createdFiles.append(mi.path);
    }

    // ── Best-effort font import ─────────────────────────────────────────
    const QJsonArray fontArr = manifest.value(QStringLiteral("fonts")).toArray();
    for (const QJsonValue& v : fontArr) {
        const QJsonObject e = v.toObject();
        const QString hash   = e.value(QStringLiteral("hash")).toString();
        const QString family = e.value(QStringLiteral("family")).toString();
        const qint64  expected = e.value(QStringLiteral("bytes")).toVariant().toLongLong();
        if (hash.isEmpty()) continue;

        QString entryName;
        for (const QString& candidate : zip.entryNames()) {
            if (candidate.startsWith(QStringLiteral("fonts/") + hash)) {
                entryName = candidate;
                break;
            }
        }
        if (entryName.isEmpty()) {
            report.fontWarnings.append(QStringLiteral(
                "missing font entry for '%1' (hash %2…)").arg(family, hash.left(8)));
            continue;
        }
        const QByteArray bytes = zip.readEntry(entryName);
        if (bytes.isEmpty() || bytes.size() != expected || sha256Hex(bytes) != hash) {
            report.fontWarnings.append(QStringLiteral(
                "integrity check failed for '%1'").arg(family));
            continue;
        }

        if (!m_fonts) {
            report.fontWarnings.append(QStringLiteral(
                "FontService not wired — skipped '%1'").arg(family));
            continue;
        }

        // FontService.importFontFile wants a path, so stage to disk first.
        const QString stagingDir =
            QDir(db::DbPaths::importStagingDir())
                .filePath(QUuid::createUuid().toString(QUuid::WithoutBraces));
        QDir().mkpath(stagingDir);
        const QString stagingPath = QDir(stagingDir).filePath(hash);
        QFile out(stagingPath);
        if (!out.open(QIODevice::WriteOnly)) {
            report.fontWarnings.append(QStringLiteral(
                "cannot stage font '%1': %2").arg(family, out.errorString()));
            continue;
        }
        out.write(bytes);
        out.close();

        const UserFont uf = m_fonts->importFontFile(stagingPath);
        QFile::remove(stagingPath);
        QDir(stagingDir).removeRecursively();
        if (uf.id == 0) {
            report.fontWarnings.append(QStringLiteral(
                "FontService refused '%1': %2")
                .arg(family, m_fonts->lastError()));
            continue;
        }
        if (!uf.path.isEmpty()) createdFiles.append(uf.path);
    }

    // ── Rewrite tokens with resolved media ids ──────────────────────────
    const QVariantMap runtimeTokens =
        rewriteTokensForImport(onDiskTokens, hashToMediaId);

    // Validate rewritten tokens. A failure here IS catastrophic — the
    // bundle's token shape is corrupt independently of media availability,
    // and creating the theme row with broken tokens would yield an
    // unusable artifact that the editor would later refuse to save.
    //
    // Dispatching on shape rather than pinning v2: a bundle written by an
    // older build carries v2 tokens, a current one carries v3, and
    // rewriteTokensForImport above normalises whatever it was handed. Both
    // have to pass here or importing an old .craterheme starts failing on
    // "version must be 2" the day exports move on.
    const QStringList errs = validateTokens(runtimeTokens);
    if (!errs.isEmpty()) {
        report.errorMessage = QStringLiteral("theme.json schema errors: %1")
                                  .arg(errs.join(QStringLiteral("; ")));
        m_lastImportError = report.errorMessage;
        rollbackFiles();
        return report;
    }

    // ── Resolve a unique name and INSERT ────────────────────────────────
    QString name = manifest.value(QStringLiteral("name")).toString().trimmed();
    if (name.isEmpty()) name = QStringLiteral("Imported Theme");
    try {
        name = resolveImportName(m_impl->countByKindName, kind, name);
    } catch (const db::Error& e) {
        report.errorMessage = QStringLiteral("DB lookup failed: %1").arg(e.message());
        m_lastImportError = report.errorMessage;
        rollbackFiles();
        return report;
    }

    const qint64 newId = create(kind, name, runtimeTokens);
    if (newId == 0) {
        report.errorMessage = QStringLiteral("theme INSERT failed");
        m_lastImportError = report.errorMessage;
        rollbackFiles();
        return report;
    }

    report.themeId = newId;
    qInfo().noquote() << "ThemeService: imported theme" << newId << "(" << name
                      << ") — media warnings:" << report.mediaWarnings.size()
                      << "font warnings:" << report.fontWarnings.size();
    return report;
}

void ThemeService::sweepImportStaging()
{
    // The bundle import path (importThemeFile) creates per-import temp
    // directories under AppDataLocation/.import-staging/<uuid>/ and
    // cleans them up on success/failure. A process kill mid-import would
    // leak the directory. Sweep at startup so the leak is bounded to one
    // run. Idempotent — safe to call when the directory doesn't exist.
    QDir staging(db::DbPaths::importStagingDir());
    if (!staging.exists()) return;
    const auto entries = staging.entryList(
        QDir::Dirs | QDir::Files | QDir::NoDotAndDotDot | QDir::Hidden);
    int swept = 0;
    for (const QString& name : entries) {
        QDir(staging.filePath(name)).removeRecursively();
        ++swept;
    }
    if (swept > 0) {
        qInfo().noquote() << "ThemeService::sweepImportStaging: removed"
                          << swept << "leftover staging entries";
    }
}

qint64 ThemeService::duplicateTheme(qint64 id, QString newName)
{
    if (!m_impl) return 0;
    const Theme src = theme(id);
    if (src.id == 0) return 0;
    const QString name = newName.isEmpty()
        ? QStringLiteral("%1 (Copy)").arg(src.name)
        : newName;
    return create(src.kind, name, src.tokens);
}

namespace {

// ── Reading an authored theme out of arbitrary text ────────────────────
// Shared by the file importer and the editor's paste-from-AI path. One
// reader because the two must agree on what a theme file IS: a paste that
// the editor accepts and a file that the importer rejects would send the
// user hunting for a difference that has no reason to exist.

// Pulls the JSON object out of text that may carry chat-UI packaging.
// Returns empty when there is no object in there at all.
QByteArray extractJsonObject(const QString& raw)
{
    QString s = raw.trimmed();

    // Chat UIs fence code, usually as ```json ... ```. Take the inside of
    // the first fenced block when there is one.
    const int fenceOpen = s.indexOf(QStringLiteral("```"));
    if (fenceOpen >= 0) {
        const int lineEnd = s.indexOf(QLatin1Char('\n'), fenceOpen);
        if (lineEnd > 0) {
            const int fenceClose = s.indexOf(QStringLiteral("```"), lineEnd);
            if (fenceClose > lineEnd) {
                s = s.mid(lineEnd + 1, fenceClose - lineEnd - 1);
            }
        }
    }

    // Then take the outermost braces, which also absorbs any "Here is your
    // theme:" preamble that came through without a fence.
    const int first = s.indexOf(QLatin1Char('{'));
    const int last  = s.lastIndexOf(QLatin1Char('}'));
    if (first < 0 || last <= first) return {};
    return s.mid(first, last - first + 1).toUtf8();
}

struct ThemeEnvelope
{
    QString     name;
    QString     kind;
    QVariantMap tokens;
    QString     error;      // non-empty means nothing usable came back
};

// Reads { name, kind, tokens } out of the object, deliberately WITHOUT
// judging whether name and kind are acceptable. Each caller enforces that
// itself, because the two paths disagree on purpose: a file becomes a new
// library row and needs a name, while a paste lands in an editor that
// already has one.
ThemeEnvelope readThemeEnvelope(const QByteArray& bytes)
{
    ThemeEnvelope out;
    if (bytes.isEmpty()) {
        out.error = QStringLiteral("no JSON object found");
        return out;
    }

    QJsonParseError perr{};
    const QJsonDocument doc = QJsonDocument::fromJson(bytes, &perr);
    if (doc.isNull() || !doc.isObject()) {
        out.error = QStringLiteral("not valid JSON: %1").arg(perr.errorString());
        return out;
    }

    const QJsonObject root = doc.object();
    out.name = root.value(QStringLiteral("name")).toString();
    out.kind = root.value(QStringLiteral("kind")).toString();

    const QJsonValue tv = root.value(QStringLiteral("tokens"));
    if (tv.isObject()) {
        out.tokens = tv.toObject().toVariantMap();
        return out;
    }

    // A model asked for a theme quite often returns the tokens object on its
    // own, with no envelope around it. That is unambiguous to detect, so
    // recognise it rather than rejecting a reply that is only missing a
    // wrapper. `tokens` stays empty when it is neither, and the caller
    // reports the missing-tokens error in its own words.
    if (root.contains(QStringLiteral("layouts"))
        || root.contains(QStringLiteral("nodes"))
        || root.contains(QStringLiteral("version"))) {
        out.tokens = root.toVariantMap();
        out.name.clear();
        out.kind.clear();
    }
    return out;
}

}  // namespace

QString ThemeService::designPrompt(QString kind, QString brief, QVariantMap startFrom)
{
    return prompt::designPrompt(kind, brief, startFrom);
}

QVariantMap ThemeService::parseThemeJsonText(QString text)
{
    QVariantMap out;
    out[QStringLiteral("ok")] = false;

    const ThemeEnvelope env = readThemeEnvelope(extractJsonObject(text));
    if (!env.error.isEmpty()) {
        out[QStringLiteral("error")] = env.error;
        return out;
    }
    if (env.tokens.isEmpty()) {
        out[QStringLiteral("error")] =
            QStringLiteral("no \"tokens\" object in the reply");
        return out;
    }

    // Same validator the importer and Save both run, so anything accepted
    // here is already known to survive the trip to the database.
    const QStringList errs = validateTokens(env.tokens);
    if (!errs.isEmpty()) {
        out[QStringLiteral("error")] = errs.join(QStringLiteral(" · "));
        return out;
    }

    out[QStringLiteral("ok")]     = true;
    out[QStringLiteral("error")]  = QString();
    out[QStringLiteral("name")]   = env.name;
    out[QStringLiteral("kind")]   = env.kind;
    out[QStringLiteral("tokens")] = env.tokens;
    return out;
}

qint64 ThemeService::importThemeJsonFile(QString filePath)
{
    // Plain-JSON theme import — the format a designer (or Claude) authors by
    // hand. Unlike importThemeFile's .craterheme ZIP, a JSON theme references
    // no bundled media/fonts, so there is no asset relocation: it's just
    // validate-and-create. See qt/docs/theme-schema.md for the authored shape.
    m_lastImportError.clear();
    if (!m_impl) { m_lastImportError = QStringLiteral("theme service not initialized"); return 0; }

    QFile f(filePath);
    if (!f.open(QIODevice::ReadOnly)) {
        m_lastImportError = QStringLiteral("cannot open file: %1").arg(f.errorString());
        return 0;
    }
    const QByteArray bytes = f.readAll();
    f.close();

    // Shared with the editor's paste-from-AI path, so a reply saved straight
    // to a .json file imports on the same terms it would have pasted on --
    // markdown fences and a stray preamble included.
    const ThemeEnvelope env = readThemeEnvelope(extractJsonObject(QString::fromUtf8(bytes)));
    if (!env.error.isEmpty()) {
        m_lastImportError = env.error;
        return 0;
    }

    const QString name = env.name;
    const QString kind = env.kind;
    if (name.isEmpty()) {
        m_lastImportError = QStringLiteral("missing top-level \"name\"");
        return 0;
    }
    if (kind != QLatin1String("song")
        && kind != QLatin1String("scripture")
        && kind != QLatin1String("presentation")
        && kind != QLatin1String("strongs")
        && kind != QLatin1String("overlay")) {
        m_lastImportError = QStringLiteral("\"kind\" must be song, scripture, presentation, strongs or overlay");
        return 0;
    }

    if (env.tokens.isEmpty()) {
        m_lastImportError = QStringLiteral("missing \"tokens\" object");
        return 0;
    }
    const QVariantMap tokens = env.tokens;

    // Field-level validation up front so the operator sees a precise message
    // (create() also validates, but only logs + returns 0 — we want the text).
    // Dispatched on shape, because a hand-authored JSON theme is legitimately
    // either version: the v2 documented before layouts existed still imports,
    // and create() upgrades it on the way in.
    const QStringList errs = validateTokens(tokens);
    if (!errs.isEmpty()) {
        m_lastImportError = QStringLiteral("invalid theme tokens: %1")
                                .arg(errs.join(QStringLiteral("; ")));
        return 0;
    }

    try {
        // Collision-safe name within the kind — same " (Import)" suffixing the
        // bundle path uses, so re-importing never silently shadows a theme.
        const QString unique = resolveImportName(m_impl->countByKindName, kind, name);
        const qint64 id = create(kind, unique, tokens);
        if (id == 0 && m_lastImportError.isEmpty()) {
            m_lastImportError = QStringLiteral("theme insert failed");
        }
        return id;
    } catch (const db::Error& e) {
        m_lastImportError = e.message();
        return 0;
    }
}

void ThemeService::reload()
{
    invalidateCache();
}

}  // namespace crater
