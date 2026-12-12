#!/usr/bin/env bash
# Build, deploy, and package Crater for macOS distribution.
#
# Mirrors qt/scripts/release.ps1 (the Windows driver): same version-parsing,
# same Bible-DB resolution order, same dist/ layout. Produces a .app bundle,
# a portable .zip of that bundle, and a .dmg installer.
#
# Designed to run from a clean shell on a dev machine, and to be invoked
# verbatim by the GitHub Actions release workflow.
#
# Flags:
#   --qt-dir <path>          Qt macOS kit (clang_64 / macos). Otherwise
#                            $QT_ROOT_DIR (set by install-qt-action), then
#                            Homebrew, then /Applications/Qt.
#   --version <X.Y.Z>        Overrides version parsed from CMakeLists.txt.
#                            CI passes the git tag here (with leading 'v'
#                            stripped) so the tag is the authoritative
#                            version for the artifacts.
#   --skip-build             Skip cmake configure + build (iterate on packaging).
#   --skip-dmg               Skip the .dmg step; produce .zip only.
#   --skip-zip               Skip the .zip step; produce .dmg only.
#   --skip-notarize          Sign but don't notarize (faster local iteration).
#
# Signing / notarization (env):
#   APPLE_DEVELOPER_ID       "Developer ID Application: Name (TEAMID)". Unset
#                            means an ad-hoc signature and no notarization.
#   NOTARY_PROFILE           notarytool keychain profile (local machines;
#                            create with `xcrun notarytool store-credentials`).
#   APPLE_ID, APPLE_TEAM_ID, APPLE_APP_PASSWORD
#                            Notarization login when there's no profile (CI).
#   --clean                  Wipe build-release/ and dist/ before starting.

set -euo pipefail

# ── Pretty output ──────────────────────────────────────────────────────────
# Honor NO_COLOR; fall back to no-op when stdout is not a TTY (CI logs).
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
    C_STEP=$'\033[36m'; C_DONE=$'\033[32m'; C_WARN=$'\033[33m'; C_OFF=$'\033[0m'
else
    C_STEP=''; C_DONE=''; C_WARN=''; C_OFF=''
fi
step() { printf '%s>>> %s%s\n' "$C_STEP" "$*" "$C_OFF"; }
done_msg() { printf '%s    %s%s\n' "$C_DONE" "$*" "$C_OFF"; }
warn() { printf '%sWARNING: %s%s\n' "$C_WARN" "$*" "$C_OFF" >&2; }

# ── Args ───────────────────────────────────────────────────────────────────
QT_DIR=''
CONFIGURATION='Release'
VERSION_OVERRIDE=''
SKIP_BUILD=0
SKIP_DMG=0
SKIP_ZIP=0
SKIP_NOTARIZE=0
CLEAN=0

while [[ $# -gt 0 ]]; do
    case "$1" in
        --qt-dir)     QT_DIR="$2"; shift 2 ;;
        --version)    VERSION_OVERRIDE="$2"; shift 2 ;;
        --config)     CONFIGURATION="$2"; shift 2 ;;
        --skip-build) SKIP_BUILD=1; shift ;;
        --skip-dmg)   SKIP_DMG=1; shift ;;
        --skip-zip)   SKIP_ZIP=1; shift ;;
        --skip-notarize) SKIP_NOTARIZE=1; shift ;;
        --clean)      CLEAN=1; shift ;;
        -h|--help)
            sed -n '2,32p' "$0" | sed 's/^# \{0,1\}//'
            exit 0 ;;
        *) echo "Unknown arg: $1" >&2; exit 2 ;;
    esac
done

# ── Paths ──────────────────────────────────────────────────────────────────
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
QT_ROOT="$(cd "$SCRIPT_DIR/.." && pwd)"
# Release-specific build dir, parallel to Windows' build-release/; never
# collides with the dev tree's build/.
BUILD_DIR="$QT_ROOT/build-release"
DIST_ROOT="$QT_ROOT/dist"
APP_STAGE_DIR="$DIST_ROOT/Crater"           # the staging directory
# Staged as "Crater.app" (the build makes crater.app) so Finder, the DMG and
# /Applications show the capitalised name. APFS and HFS+ volumes are
# case-insensitive by default, so dragging it over an existing crater.app
# replaces it rather than adding a second copy.
APP_BUNDLE="$APP_STAGE_DIR/Crater.app"
PACKAGING_DIR="$QT_ROOT/packaging"

# Bible DB: same fixed Release asset as the Windows driver. There is no
# electron-tree fallback: that copy carries copyrighted translations.
BIBLE_DB_PATH="$PACKAGING_DIR/bibles.sqlite"
BIBLE_DB_URL='https://github.com/vygr-labs/crater-v2/releases/download/data-v2/bibles.sqlite'
BIBLE_DB_SHA256='004c641e918631be24ba46bd952873d2eb2decde4ef64771e6d795125690ca68'

# Strong's concordance databases — same Release-asset pipeline as the Bible DB.
# StrongsService (core/src/StrongsService.cpp) looks for them at <exe>/legacy/
# next to bibles.sqlite. "name:sha256" pairs, iterated in the staging step.
STRONGS_DB_LOCAL_DIR="$QT_ROOT/../electron/src/assets/default/databases"
STRONGS_DB_URL_BASE='https://github.com/vygr-labs/crater-v2/releases/download/data-v1'
STRONGS_DBS=(
    "strongs-dictionary.sqlite:27890d55e17f15c717509538cc246005600a99938e5f212aa82131a478c89a38"
    "strongs-bible.sqlite:8934fdf629865eca7d4d16cbe3ec29d913d03c6b2ef0ec4294484d73232cb2d4"
)

# ── Resolve Qt ─────────────────────────────────────────────────────────────
# 1. --qt-dir wins.  2. $QT_ROOT_DIR (install-qt-action).  3. common installer
# paths.  We look for macdeployqt as the sentinel since that's the binary the
# script actually invokes; presence of bin/macdeployqt means the kit is real.
resolve_qt_dir() {
    if [[ -n "$QT_DIR" ]]; then
        [[ -x "$QT_DIR/bin/macdeployqt" ]] || {
            echo "Explicit --qt-dir missing bin/macdeployqt: $QT_DIR" >&2; exit 1; }
        echo "$QT_DIR"; return
    fi
    if [[ -n "${QT_ROOT_DIR:-}" && -x "$QT_ROOT_DIR/bin/macdeployqt" ]]; then
        echo "$QT_ROOT_DIR"; return
    fi
    # Common dev-box locations: Homebrew (Apple Silicon + Intel) and the
    # official Qt installer's default install root. Newest version wins.
    local roots=( /opt/homebrew/opt/qt /usr/local/opt/qt )
    for r in "${roots[@]}"; do
        if [[ -x "$r/bin/macdeployqt" ]]; then echo "$r"; return; fi
    done
    if [[ -d "$HOME/Qt" ]]; then
        # /Users/you/Qt/6.11.1/macos/bin/macdeployqt
        local newest
        newest=$(/bin/ls -1 "$HOME/Qt" 2>/dev/null \
            | grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' \
            | sort -t. -k1,1n -k2,2n -k3,3n -r | head -n1 || true)
        if [[ -n "$newest" && -x "$HOME/Qt/$newest/macos/bin/macdeployqt" ]]; then
            echo "$HOME/Qt/$newest/macos"; return
        fi
    fi
    cat >&2 <<EOF
Could not locate a Qt macOS kit. Tried:
  --qt-dir parameter        (not supplied)
  \$QT_ROOT_DIR             ${QT_ROOT_DIR:-not set}
  /opt/homebrew/opt/qt, /usr/local/opt/qt
  \$HOME/Qt/<version>/macos

Pass --qt-dir explicitly, e.g.:
  ./scripts/release.sh --qt-dir \$HOME/Qt/6.11.1/macos
EOF
    exit 1
}

# ── Version ────────────────────────────────────────────────────────────────
# `tr '\n' ' '` flattens the file so the multi-line
# `project(Crater\n    VERSION 0.6.0 ...)` declaration matches a single-line
# regex. Line-oriented sed would only see `project(Crater` and `VERSION 0.6.0`
# as separate inputs and miss the cross-line match.
CMAKE_VERSION=$(tr '\n' ' ' < "$QT_ROOT/CMakeLists.txt" \
    | sed -nE 's/.*project\(Crater[[:space:]]+VERSION[[:space:]]+([0-9.]+).*/\1/p')
if [[ -z "$CMAKE_VERSION" ]]; then
    echo "Could not parse 'project(Crater VERSION ...)' from CMakeLists.txt" >&2
    exit 1
fi
VERSION="${VERSION_OVERRIDE:-$CMAKE_VERSION}"
if [[ -n "$VERSION_OVERRIDE" && "$VERSION_OVERRIDE" != "$CMAKE_VERSION" ]]; then
    warn "Version override ($VERSION_OVERRIDE) differs from CMakeLists ($CMAKE_VERSION). Using override for artifact names; binary will still report $CMAKE_VERSION."
fi
step "Crater version: $VERSION"

QT_DIR_RESOLVED=$(resolve_qt_dir)
step "Qt kit: $QT_DIR_RESOLVED"
MACDEPLOYQT="$QT_DIR_RESOLVED/bin/macdeployqt"

# ── Clean ──────────────────────────────────────────────────────────────────
if [[ $CLEAN -eq 1 ]]; then
    step 'Cleaning build/ and dist/'
    rm -rf "$BUILD_DIR" "$DIST_ROOT"
fi

# ── Configure + build ──────────────────────────────────────────────────────
# Same generator + caching story as the Windows driver: Ninja Multi-Config
# is the only generator that honors CMAKE_<LANG>_COMPILER_LAUNCHER (so sccache
# / ccache works on this script too), and Multi-Config preserves the
# `cmake --build --config Release` semantics used everywhere else.
if [[ $SKIP_BUILD -eq 0 ]]; then
    step "Configuring CMake (Qt at $QT_DIR_RESOLVED)"
    export CMAKE_PREFIX_PATH="$QT_DIR_RESOLVED"
    if [[ -f "$BUILD_DIR/CMakeCache.txt" ]]; then
        step "Reusing existing cache in $BUILD_DIR"
        cmake -S "$QT_ROOT" -B "$BUILD_DIR"
    else
        # CMAKE_OSX_ARCHITECTURES="arm64;x86_64" produces a universal Mach-O
        # binary that runs natively on both Apple Silicon and Intel. Each
        # translation unit is compiled twice (clang spawns one cc1 per arch
        # and `lipo`s the outputs into a fat object), so build wall-clock
        # is roughly 2x. The Qt frameworks shipped with the `clang_64` kit
        # are already universal, so this is the only knob we need.
        # Without this, on a macos-14 (Apple Silicon) runner CMake defaults
        # to arm64-only and the artifact won't open on Intel Macs.
        cmake -S "$QT_ROOT" -B "$BUILD_DIR" \
            -G 'Ninja Multi-Config' \
            -DCMAKE_OSX_ARCHITECTURES='arm64;x86_64'
    fi
    step "Building $CONFIGURATION"
    cmake --build "$BUILD_DIR" --config "$CONFIGURATION" --parallel
fi

# Locate the built .app. MACOSX_BUNDLE ON in qt/app/CMakeLists.txt produces
# crater.app; Ninja Multi-Config drops it at <build>/crater.app (no per-config
# subdir, because RUNTIME_OUTPUT_DIRECTORY is pinned to ${CMAKE_BINARY_DIR}).
APP_CANDIDATES=(
    "$BUILD_DIR/crater.app"
    "$BUILD_DIR/$CONFIGURATION/crater.app"
)
BUILT_APP=''
for c in "${APP_CANDIDATES[@]}"; do
    if [[ -d "$c" ]]; then BUILT_APP="$c"; break; fi
done
if [[ -z "$BUILT_APP" ]]; then
    echo "crater.app not found. Looked in: ${APP_CANDIDATES[*]}" >&2
    exit 1
fi
step "Built bundle: $BUILT_APP"

# ── Stage ──────────────────────────────────────────────────────────────────
step "Staging to $APP_STAGE_DIR"
rm -rf "$APP_STAGE_DIR"
mkdir -p "$APP_STAGE_DIR"
# -R preserves symlinks inside the .app (frameworks rely on Versions/Current
# symlinks; a plain `cp -r` would dereference them and bloat the bundle).
cp -R "$BUILT_APP" "$APP_BUNDLE"

# ── macdeployqt ────────────────────────────────────────────────────────────
# -qmldir scans our QML and bundles only the modules we actually import,
# the same trick we use on Windows. Without it macdeployqt would still
# ship the lot, just much larger.
# We deliberately do NOT pass -dmg here. macdeployqt's built-in DMG creator
# produces a minimal disk image with no background, no /Applications drop
# target, and a fixed window size. We build a nicer DMG via hdiutil below.
step 'Running macdeployqt'
"$MACDEPLOYQT" "$APP_BUNDLE" \
    -qmldir="$QT_ROOT/app/qml" \
    -always-overwrite

# Strip Qt SQL driver plugins Crater doesn't use. The Qt 6.11 macOS kit
# bundles ODBC / Postgres / Mimer drivers that reference Homebrew libs
# (libiodbc, libpq, libmimerapi) which aren't on GHA runners — macdeployqt
# logs ERROR while trying to rewrite their dylib paths, the bundle ends up
# carrying broken plugins that would fail at runtime anyway, and only the
# qsqlite driver (statically linked) is actually used by the app.
# Removing them post-deployqt cleans the bundle and silences the noise.
SQLDRIVERS_DIR="$APP_BUNDLE/Contents/PlugIns/sqldrivers"
if [[ -d "$SQLDRIVERS_DIR" ]]; then
    for unwanted in libqsqlodbc.dylib libqsqlpsql.dylib libqsqlmimer.dylib; do
        rm -f "$SQLDRIVERS_DIR/$unwanted"
    done
fi

# ── Stage Bible DB ─────────────────────────────────────────────────────────
# Importer (core/src/import/ElectronDataImporter.cpp) walks up from the exe
# (crater.app/Contents/MacOS/crater) and checks Resources/legacy/ at each
# hop, so this is found at hop 1:
#   crater.app/Contents/Resources/legacy/bibles.sqlite
# It must NOT go in Contents/MacOS/ like the Windows layout: that folder may
# only hold code, and data there breaks the bundle signature (the "Crater is
# damaged" reports). scripts/macos-sign.sh refuses to sign such a bundle.
step 'Staging Bible database'
if [[ ! -f "$BIBLE_DB_PATH" ]]; then
    step "Downloading bibles.sqlite from $BIBLE_DB_URL"
    mkdir -p "$PACKAGING_DIR"
    curl -fSL --retry 3 -o "$BIBLE_DB_PATH" "$BIBLE_DB_URL"
fi
# shasum -a 256 is the macOS-native equivalent of sha256sum.
ACTUAL_SHA=$(shasum -a 256 "$BIBLE_DB_PATH" | awk '{print $1}')
if [[ "$ACTUAL_SHA" != "$BIBLE_DB_SHA256" ]]; then
    rm -f "$BIBLE_DB_PATH"
    echo "bibles.sqlite SHA-256 mismatch. Expected $BIBLE_DB_SHA256, got $ACTUAL_SHA. The cached/downloaded file has been removed; rerun to refetch." >&2
    exit 1
fi
LEGACY_DIR="$APP_BUNDLE/Contents/Resources/legacy"
mkdir -p "$LEGACY_DIR"
cp "$BIBLE_DB_PATH" "$LEGACY_DIR/bibles.sqlite"
done_msg "bibles.sqlite staged to $LEGACY_DIR"

# The GPL travels with the binaries, and so do the third-party notices.
cp "$QT_ROOT/LICENSE" "$QT_ROOT/THIRD_PARTY_NOTICES.md" "$APP_BUNDLE/Contents/Resources/"

# ── Stage Strong's DBs ─────────────────────────────────────────────────────
# Same walk-up target as the Bible DB above, into the same legacy/ dir. The
# loop keeps the two files (dictionary + KJV-with-Strong's) DRY.
step "Staging Strong's databases"
for entry in "${STRONGS_DBS[@]}"; do
    name="${entry%%:*}"
    want_sha="${entry##*:}"
    dst="$PACKAGING_DIR/$name"
    if [[ ! -f "$dst" ]]; then
        if [[ -f "$STRONGS_DB_LOCAL_DIR/$name" ]]; then
            step "Importing $name from sibling electron tree"
            mkdir -p "$PACKAGING_DIR"
            cp "$STRONGS_DB_LOCAL_DIR/$name" "$dst"
        else
            step "Downloading $name from $STRONGS_DB_URL_BASE/$name"
            mkdir -p "$PACKAGING_DIR"
            curl -fSL --retry 3 -o "$dst" "$STRONGS_DB_URL_BASE/$name"
        fi
    fi
    actual_sha=$(shasum -a 256 "$dst" | awk '{print $1}')
    if [[ "$actual_sha" != "$want_sha" ]]; then
        rm -f "$dst"
        echo "$name SHA-256 mismatch. Expected $want_sha, got $actual_sha. The cached/downloaded file has been removed; rerun to refetch." >&2
        exit 1
    fi
    cp "$dst" "$LEGACY_DIR/$name"
done
done_msg "Strong's databases staged to $LEGACY_DIR"

# ── Codesign ───────────────────────────────────────────────────────────────
# Always the LAST change to the bundle besides the notarization staple:
# anything copied in after this breaks the seal, and a quarantined app with a
# broken seal on Apple Silicon shows "Crater is damaged and can't be opened"
# with no way past it. Without APPLE_DEVELOPER_ID the bundle is signed
# ad-hoc, and users get the "Apple could not verify" prompt and Privacy &
# Security > Open Anyway on first launch.
if [[ -z "${APPLE_DEVELOPER_ID:-}" ]]; then
    warn 'APPLE_DEVELOPER_ID not set — signing ad-hoc. Users will need Open Anyway on first launch.'
fi
bash "$SCRIPT_DIR/macos-sign.sh" "$APP_BUNDLE" "${APPLE_DEVELOPER_ID:--}" \
    "$PACKAGING_DIR/crater.entitlements"

# ── Notarize + staple ──────────────────────────────────────────────────────
# Apple scans the signed app and issues a ticket; stapling writes the ticket
# into the bundle so Gatekeeper accepts it offline, with no Open Anyway step.
# Runs before the ZIP/DMG so both carry the stapled app.
notary_auth=()
if [[ -n "${NOTARY_PROFILE:-}" ]]; then
    notary_auth=(--keychain-profile "$NOTARY_PROFILE")
elif [[ -n "${APPLE_ID:-}" && -n "${APPLE_TEAM_ID:-}" && -n "${APPLE_APP_PASSWORD:-}" ]]; then
    notary_auth=(--apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" --password "$APPLE_APP_PASSWORD")
fi
if [[ -z "${APPLE_DEVELOPER_ID:-}" ]]; then
    : # ad-hoc: nothing to notarize
elif [[ $SKIP_NOTARIZE -eq 1 ]]; then
    warn '--skip-notarize: the bundle is signed but not notarized.'
elif [[ ${#notary_auth[@]} -eq 0 ]]; then
    warn 'No NOTARY_PROFILE or APPLE_ID/APPLE_TEAM_ID/APPLE_APP_PASSWORD — signed but not notarized.'
else
    step "Notarizing (usually a few minutes; a new account's first ones can take much longer)"
    NOTARY_ZIP="$DIST_ROOT/.notarize-crater.zip"
    rm -f "$NOTARY_ZIP"
    ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"
    NOTARY_OUT=$(xcrun notarytool submit "$NOTARY_ZIP" "${notary_auth[@]}" \
        --wait --timeout 45m --output-format json) || true
    rm -f "$NOTARY_ZIP"
    NOTARY_ID=$(printf '%s' "$NOTARY_OUT" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("id",""))' 2>/dev/null || true)
    NOTARY_STATUS=$(printf '%s' "$NOTARY_OUT" | /usr/bin/python3 -c 'import json,sys; print(json.load(sys.stdin).get("status",""))' 2>/dev/null || true)
    if [[ "$NOTARY_STATUS" != "Accepted" ]]; then
        echo "Notarization failed (status: ${NOTARY_STATUS:-none}). notarytool said:" >&2
        printf '%s\n' "$NOTARY_OUT" >&2
        # Apple's log names the exact files and reasons it rejected.
        [[ -n "$NOTARY_ID" ]] && xcrun notarytool log "$NOTARY_ID" "${notary_auth[@]}" >&2 || true
        exit 1
    fi
    done_msg "Accepted (submission $NOTARY_ID)"
    # The ticket can take a little while to reach Apple's lookup service
    # after Accepted; stapling at once then fails with error 65.
    for attempt in 1 2 3 4 5; do
        if xcrun stapler staple "$APP_BUNDLE"; then break; fi
        if (( attempt == 5 )); then
            echo "Stapling failed after $attempt attempts" >&2
            exit 1
        fi
        warn "stapler failed (attempt $attempt); retrying in 30s..."
        sleep 30
    done
    xcrun stapler validate "$APP_BUNDLE"
    spctl --assess --type execute -vv "$APP_BUNDLE"
fi
# Again after stapling. A bundle that fails this would show up as "damaged"
# on the user's Mac.
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"
done_msg 'Signature verified'

# ── ZIP ────────────────────────────────────────────────────────────────────
if [[ $SKIP_ZIP -eq 0 ]]; then
    ZIP_NAME="Crater-$VERSION-macos.zip"
    ZIP_PATH="$DIST_ROOT/$ZIP_NAME"
    rm -f "$ZIP_PATH"
    step "Creating $ZIP_NAME"
    # `ditto -c -k --keepParent` is the Apple-blessed way to zip a .app —
    # it preserves extended attributes, resource forks, and symlinks
    # (regular `zip` corrupts the Versions/Current chain inside Qt
    # frameworks, and the bundle then fails Gatekeeper validation).
    ditto -c -k --keepParent "$APP_BUNDLE" "$ZIP_PATH"
    done_msg "$ZIP_PATH"
fi

# ── DMG ────────────────────────────────────────────────────────────────────
# dmgbuild lays out the window (background, icon positions, size) by writing
# the DMG's .DS_Store itself instead of scripting Finder, so it behaves the
# same headless on CI. Layout: packaging/dmg/settings.py; artwork:
# packaging/dmg/background.tiff (from packaging/dmg/make-background.py).
# It's installed into a venv in the build dir, pinned, so local runs and CI
# use the same version.
if [[ $SKIP_DMG -eq 0 ]]; then
    DMG_NAME="Crater-$VERSION-macos.dmg"
    DMG_PATH="$DIST_ROOT/$DMG_NAME"
    rm -f "$DMG_PATH"
    step "Creating $DMG_NAME"
    DMGBUILD_VENV="$BUILD_DIR/dmgbuild-venv"
    if [[ ! -x "$DMGBUILD_VENV/bin/dmgbuild" ]]; then
        python3 -m venv "$DMGBUILD_VENV"
        "$DMGBUILD_VENV/bin/pip" install --quiet 'dmgbuild==1.6.5'
    fi
    # A volume left mounted from an earlier run makes the build fail with
    # "Resource busy".
    hdiutil detach "/Volumes/Crater $VERSION" -force >/dev/null 2>&1 || true
    # Retry loop: hdiutil (which dmgbuild drives) on GitHub Actions macOS
    # runners intermittently fails with "Resource busy", usually Spotlight
    # or fseventsd briefly holding a file. Three attempts is enough.
    dmg_attempt=1
    while true; do
        if "$DMGBUILD_VENV/bin/dmgbuild" \
            -s "$PACKAGING_DIR/dmg/settings.py" \
            -D app="$APP_BUNDLE" \
            -D background="$PACKAGING_DIR/dmg/background.tiff" \
            "Crater $VERSION" "$DMG_PATH"; then
            break
        fi
        if (( dmg_attempt >= 3 )); then
            echo "dmgbuild failed after $dmg_attempt attempts" >&2
            exit 1
        fi
        warn "dmgbuild failed (attempt $dmg_attempt); retrying in 5s..."
        sleep 5
        dmg_attempt=$((dmg_attempt + 1))
    done
    # Check the copy inside the image is still validly signed and stapled,
    # i.e. what the user actually drags to Applications.
    DMG_MOUNT=$(mktemp -d)
    hdiutil attach -quiet -nobrowse -readonly -mountpoint "$DMG_MOUNT" "$DMG_PATH"
    codesign --verify --deep --strict "$DMG_MOUNT/Crater.app"
    if [[ -n "${APPLE_DEVELOPER_ID:-}" && $SKIP_NOTARIZE -eq 0 && ${#notary_auth[@]} -gt 0 ]]; then
        xcrun stapler validate "$DMG_MOUNT/Crater.app"
    fi
    hdiutil detach -quiet "$DMG_MOUNT"
    rmdir "$DMG_MOUNT"
    done_msg "$DMG_PATH"
fi

step 'Done.'
