#!/usr/bin/env bash
# script/package.sh — the branded MishoraStudio installer DMG, signed and notarized.
#
#   bash script/package.sh path/to/Exported.app   package an app exported from Xcode
#   bash script/package.sh                        archive and export first, then package
#   NOTARIZE=0 bash script/package.sh ...         layout trial, skips Apple's notary
#
# Writes dist/<App-Name>-<version>.dmg, its checksum, and <dmg>.signature for
# in-app updates: upload the DMG and the .signature together in the website
# admin, then "add as update". The window: MishoraStudio
# background (redraw with Packaging/make_dmg_background.py), Applications on the
# left, the app on the right, the app icon as the volume icon. Finder lays the
# window out, so it briefly opens on screen.
set -euo pipefail

IDENTITY="Developer ID Application: Rajeev Ranjan (SG8NYPLMNY)"
TEAM_ID="SG8NYPLMNY"
NOTARY_PROFILE="shiftos-notary"
NOTARIZE="${NOTARIZE:-1}"
# Keychain account of this app's own Sparkle key (shiftOS uses the default one).
SPARKLE_ACCOUNT="chaotic-fingers"

# An exported .app may be given relative to the caller's directory.
APP_PATH=""
if [ -n "${1:-}" ]; then APP_PATH="$(cd "$(dirname "$1")" && pwd)/$(basename "$1")"; fi
cd "$(dirname "$0")/.."
ART="$PWD/Packaging"

WORK="$(mktemp -d)"
VOLUME=""
PATHBAR=""
STATUSBAR=""
# Finder's path and status bars are global settings: hiding one on the
# installer window hides it in every Finder window, so put them back on exit.
finder_bar() { [ "$(defaults read com.apple.finder "$1" 2>/dev/null)" = 1 ] && echo true || echo false; }
cleanup() {
    if [ -n "$VOLUME" ]; then hdiutil detach "$VOLUME" -quiet 2>/dev/null || true; fi
    if [ -n "$PATHBAR" ]; then
        osascript >/dev/null 2>&1 <<OSA || echo "warning: could not restore Finder's path and status bars" >&2
tell application "Finder"
    set w to make new Finder window to (POSIX file "$WORK" as alias)
    set pathbar visible of w to $PATHBAR
    set statusbar visible of w to $STATUSBAR
    close w
end tell
OSA
    fi
    rm -rf "$WORK"
}
trap cleanup EXIT

notarize() { # <zip or dmg>
    xcrun notarytool submit "$1" --keychain-profile "$NOTARY_PROFILE" --wait | tee "$WORK/notary.log"
    grep -q "status: Accepted" "$WORK/notary.log" || { echo "error: notarization was not accepted" >&2; exit 1; }
}

if [ -z "$APP_PATH" ]; then
    echo "==> Archiving and exporting with Developer ID"
    xcodebuild -project ChaoticFingers.xcodeproj -scheme ChaoticFingers -configuration Release \
        -derivedDataPath "$WORK/dd" -archivePath "$WORK/app.xcarchive" -allowProvisioningUpdates -quiet archive
    cat > "$WORK/export.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0"><dict><key>method</key><string>developer-id</string><key>teamID</key><string>$TEAM_ID</string></dict></plist>
PLIST
    xcodebuild -exportArchive -archivePath "$WORK/app.xcarchive" -exportOptionsPlist "$WORK/export.plist" \
        -exportPath "$WORK/export" -quiet
    APP_PATH="$(echo "$WORK"/export/*.app)"
fi

[ -d "$APP_PATH" ] || { echo "error: $APP_PATH not found" >&2; exit 1; }
codesign --verify --deep --strict "$APP_PATH"

# Checked first, so a wrong key fails before any notarization.
# sign_update comes with the Sparkle package, after one Xcode build.
SIGN_UPDATE="${SIGN_UPDATE:-$(ls -d "$WORK"/dd/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update \
    "$HOME"/Library/Developer/Xcode/DerivedData/ChaoticFingers-*/SourcePackages/artifacts/sparkle/Sparkle/bin/sign_update \
    2>/dev/null | head -1 || true)}"
[ -x "$SIGN_UPDATE" ] || { echo "error: Sparkle's sign_update not found — build the project in Xcode once" >&2; exit 1; }
# The app must carry the public half of the key that signs its updates, or no
# installed copy would accept them.
PUBLIC_KEY="$("$(dirname "$SIGN_UPDATE")/generate_keys" --account "$SPARKLE_ACCOUNT" -p)"
[ "$PUBLIC_KEY" = "$(/usr/libexec/PlistBuddy -c "Print SUPublicEDKey" "$APP_PATH/Contents/Info.plist")" ] \
    || { echo "error: the app's SUPublicEDKey is not the $SPARKLE_ACCOUNT key — rebuild the app" >&2; exit 1; }
NAME="$(basename "$APP_PATH" .app)"
VERSION="$(/usr/libexec/PlistBuddy -c "Print CFBundleShortVersionString" "$APP_PATH/Contents/Info.plist")"
BUILD="$(/usr/libexec/PlistBuddy -c "Print CFBundleVersion" "$APP_PATH/Contents/Info.plist")"
# Sparkle compares the feed's version (the website publishes the marketing
# version) with CFBundleVersion. If they differ, every copy reinstalls the same
# update on each check, or never sees it at all.
[ "$VERSION" = "$BUILD" ] || { echo "error: version $VERSION but build $BUILD — set Build to $VERSION in Xcode (General tab) and export again" >&2; exit 1; }
DMG="$PWD/dist/${NAME// /-}-$VERSION.dmg"
[ -e "/Volumes/$NAME" ] && { echo "error: eject the mounted $NAME disk first" >&2; exit 1; }

# The app carries its own ticket, so it opens offline once dragged out.
if [ "$NOTARIZE" = 1 ] && ! xcrun stapler validate "$APP_PATH" >/dev/null 2>&1; then
    echo "==> Notarizing $NAME.app"
    ditto -c -k --keepParent "$APP_PATH" "$WORK/app.zip"
    notarize "$WORK/app.zip"
    xcrun stapler staple "$APP_PATH"
fi

echo "==> Staging $NAME $VERSION"
mkdir -p "$WORK/stage/.background" "$PWD/dist"
ditto "$APP_PATH" "$WORK/stage/$NAME.app"
ln -s /Applications "$WORK/stage/Applications"
tiffutil -cathidpicheck "$ART/dmg-background.png" "$ART/dmg-background@2x.png" \
    -out "$WORK/stage/.background/background.tiff" >/dev/null 2>&1

# A writable image first, so Finder can save the window layout into it.
SIZE_MB=$(( $(du -sm "$WORK/stage" | cut -f1) + 20 ))
hdiutil create -quiet -volname "$NAME" -srcfolder "$WORK/stage" \
    -fs HFS+ -format UDRW -size "${SIZE_MB}m" "$WORK/rw.dmg"
PATHBAR=$(finder_bar ShowPathbar)
STATUSBAR=$(finder_bar ShowStatusBar)
hdiutil attach -quiet -readwrite -noverify -noautoopen "$WORK/rw.dmg"
VOLUME="/Volumes/$NAME"
# Finder learns of a new disk a moment after it mounts; asking sooner fails.
for _ in $(seq 1 20); do
    [ "$(osascript -e "tell application \"Finder\" to exists disk \"$NAME\"")" = true ] && break
    sleep 0.5
done

echo "==> Laying out the installer window"
# 640×400 pt of content under macOS's 32 pt title bar; the icons sit either side
# of the background's curve.
osascript >/dev/null <<OSA
tell application "Finder"
    set theDisk to disk "$NAME"
    set w to make new Finder window to theDisk
    set current view of w to icon view
    set toolbar visible of w to false
    set statusbar visible of w to false
    set bounds of w to {200, 120, 840, 552}
    close w
    -- View options set on the folder's first window are never saved.
    set w to make new Finder window to theDisk
    set vo to icon view options of w
    set arrangement of vo to not arranged
    set icon size of vo to 128
    set text size of vo to 13
    set background picture of vo to file ".background:background.tiff" of theDisk
    set position of item "$NAME.app" of theDisk to {480, 190}
    set position of item "Applications" of theDisk to {160, 190}
    close w
end tell
OSA
# Finder holds the view options in memory until asked to update the disk.
# pBBk is the background's bookmark: once it is saved, so is the layout.
for _ in $(seq 1 15); do
    sleep 1
    osascript -e "tell application \"Finder\" to update disk \"$NAME\" without registering applications" >/dev/null
    grep -q pBBk "$VOLUME/.DS_Store" 2>/dev/null && break
done
grep -q pBBk "$VOLUME/.DS_Store" 2>/dev/null || { echo "error: Finder did not save the window layout" >&2; exit 1; }
# After Finder is done with the disk, which otherwise drops the icon.
cp "$APP_PATH/Contents/Resources/AppIcon.icns" "$VOLUME/.VolumeIcon.icns"
xcrun SetFile -a C "$VOLUME"
sync
hdiutil detach "$VOLUME" -quiet
VOLUME=""

echo "==> Compressing and signing $(basename "$DMG")"
rm -f "$DMG"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG"
codesign --sign "$IDENTITY" --timestamp "$DMG"

if [ "$NOTARIZE" = 1 ]; then
    echo "==> Notarizing the DMG"
    notarize "$DMG"
    xcrun stapler staple "$DMG"
    spctl -a -t open --context context:primary-signature -vv "$DMG"
fi
# Signed LAST: stapling changes the file, and the signature covers every byte.
echo "==> Signing for in-app updates"
LINE="$("$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" "$DMG")"
SIG="$(printf '%s' "$LINE" | sed -n 's/.*edSignature="\([^"]*\)".*/\1/p')"
"$SIGN_UPDATE" --account "$SPARKLE_ACCOUNT" --verify "$DMG" "$SIG" >/dev/null || { echo "error: the update signature does not verify" >&2; exit 1; }
printf '%s\n' "$LINE" > "$DMG.signature"
(cd dist && shasum -a 256 "$(basename "$DMG")" > "$(basename "$DMG").sha256")
echo "Done: $DMG"
