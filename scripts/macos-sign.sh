#!/usr/bin/env bash
# Sign a finished Crater.app, inside-out, as the LAST step before zipping.
#
# Usage: macos-sign.sh <path/to/Crater.app> [identity] [entitlements.plist]
#   identity      "Developer ID Application: Name (TEAMID)" from
#                 `security find-identity -v -p codesigning`, or "-" (the
#                 default) for an ad-hoc signature.
#   entitlements  Hardened-runtime exceptions for the app's main executable
#                 (packaging/crater.entitlements). Ignored for ad-hoc.
#
# Why this exists (the "Crater is damaged" reports): on Apple Silicon every
# Mach-O must carry a valid signature, and a quarantined download whose
# bundle seal is broken gets "is damaged and can't be opened" with no
# Open Anyway button. The linker and macdeployqt leave ad-hoc signatures
# behind, but release.sh used to change the bundle after that (data files
# into Contents/MacOS, the LICENSE into Resources), which broke the seal.
# Signing here, after every change, gives a valid seal; an ad-hoc one then
# gets the normal "Apple could not verify" prompt with Open Anyway.
#
# Rules this script relies on:
#   - Contents/MacOS holds code only. Data goes in Contents/Resources.
#     codesign can sign data files in MacOS only by storing their
#     signatures in extended attributes, which any copy that drops xattrs
#     (cp into the DMG, some unzip tools) loses, bringing "damaged" back.
#   - Sign nested code before its container (dylibs and frameworks before
#     the app), instead of `codesign --deep`, which Apple advises against
#     and which can skip or mis-sign nested code.
#   - Hardened runtime (--options runtime) only with a real identity. With
#     an ad-hoc signature it turns on library validation, and ad-hoc code
#     has no Team ID to match, so Qt's frameworks would fail to load.

set -euo pipefail

APP="${1:?usage: macos-sign.sh <Crater.app> [identity]}"
IDENTITY="${2:--}"
ENTITLEMENTS="${3:-}"
[[ -d "$APP/Contents/MacOS" ]] || { echo "Not an app bundle: $APP" >&2; exit 1; }

if [[ "$IDENTITY" == "-" ]]; then
    SIGN=(codesign --force --sign -)
    echo ">>> Ad-hoc signing $APP"
else
    SIGN=(codesign --force --sign "$IDENTITY" --options runtime --timestamp)
    echo ">>> Signing $APP as: $IDENTITY"
fi

# Quiet on success (codesign prints a line per file), loud on failure.
sign() {
    local out
    if ! out=$("${SIGN[@]}" "$1" 2>&1); then
        printf 'codesign failed on %s:\n%s\n' "$1" "$out" >&2
        return 1
    fi
}

# Anything in Contents/MacOS other than Mach-O code would only be sealed
# through fragile extended attributes (see above), so refuse it outright.
while IFS= read -r -d '' f; do
    if ! file -b "$f" | grep -q 'Mach-O'; then
        echo "Non-code file in Contents/MacOS (move it to Contents/Resources): $f" >&2
        exit 1
    fi
done < <(find "$APP/Contents/MacOS" -type f -print0)

# Finder info and resource forks (picked up from copies or downloads) make
# codesign fail with "resource fork, Finder information, or similar
# detritus not allowed".
xattr -cr "$APP"

# 1. Loose Mach-O files outside frameworks: Qt plugins, QML plugin dylibs,
#    anything macdeployqt copied in. Deepest paths first. The main
#    executable is left to step 3, which signs it as part of the bundle.
MAIN_EXE="$APP/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print :CFBundleExecutable' "$APP/Contents/Info.plist")"
[[ -f "$MAIN_EXE" ]] || { echo "Main executable missing: $MAIN_EXE" >&2; exit 1; }
count=0
while IFS= read -r f; do
    [[ "$f" == "$MAIN_EXE" ]] && continue
    file -b "$f" | grep -q 'Mach-O' || continue
    sign "$f"
    count=$((count + 1))
done < <(find "$APP/Contents" -type f -not -path '*.framework/*' \
            \( -name '*.dylib' -o -name '*.so' -o -perm -u+x \) \
         | awk '{ print gsub("/", "/"), $0 }' | sort -rn | cut -d' ' -f2-)
echo "    signed $count loose binaries"

# 2. Frameworks, as bundles: signing the .framework signs its binary and
#    seals its Resources in one go.
count=0
while IFS= read -r -d '' fw; do
    sign "$fw"
    count=$((count + 1))
done < <(find "$APP/Contents" -type d -name '*.framework' -prune -print0)
echo "    signed $count frameworks"

# 3. The app itself: main executable plus the seal over everything above.
#    Entitlements belong to the main executable only, and only matter under
#    hardened runtime (real identity).
if [[ "$IDENTITY" != "-" && -n "$ENTITLEMENTS" ]]; then
    SIGN+=(--entitlements "$ENTITLEMENTS")
fi
sign "$APP"

# Fail the build here, not on a user's Mac.
codesign --verify --deep --strict --verbose=2 "$APP"
echo "    signature verified"
