#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
APP_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
VERSION="${1:-$(grep '^version:' "$APP_ROOT/shard.yml" | awk '{print $2}')}"
VERSION="${VERSION#v}"
ARCH="$(uname -m)"
OUT_DIR="${OUT_DIR:-$APP_ROOT/dist}"
APP_NAME="Kino Player"
APP_BUNDLE="$OUT_DIR/${APP_NAME}.app"
CONTENTS="$APP_BUNDLE/Contents"
MACOS_DIR="$CONTENTS/MacOS"
FRAMEWORKS_DIR="$CONTENTS/Frameworks"
RESOURCES_DIR="$CONTENTS/Resources"
ENTITLEMENTS="$APP_ROOT/assets/entitlements.plist"

echo "==> Packaging ${APP_NAME} v${VERSION} (macOS ${ARCH})"

mkdir -p "$OUT_DIR"
rm -rf "$APP_BUNDLE"
mkdir -p "$MACOS_DIR" "$FRAMEWORKS_DIR" "$RESOURCES_DIR"

# 1. Build release binary
BIN_PATH="$MACOS_DIR/kino-player"
if [ -n "${PREBUILT_BINARY:-}" ] && [ -f "$PREBUILT_BINARY" ]; then
  cp "$PREBUILT_BINARY" "$BIN_PATH"
elif [ -d "$APP_ROOT/lib" ]; then
  echo "==> Building release binary (using shards lib/)..."
  (
    cd "$APP_ROOT"
    crystal build --release -Dexecution_context --link-flags="-fuse-ld=ld" -o "$BIN_PATH" main.cr
  )
else
  echo "==> Building release binary (using run.sh workspace paths)..."
  "$APP_ROOT/run.sh" --build-only "$BIN_PATH"
fi
chmod +x "$BIN_PATH"
rm -f "${BIN_PATH}.dwarf"

# 2. Bundle non-system dylibs (Homebrew / /usr/local) recursively & rewrite install names
echo "==> Bundling dynamic libraries..."
bundle_dylibs() {
  local target="$1"
  local deps dep real_dep base dest
  deps="$(otool -L "$target" | tail -n +2 | awk '{print $1}' | grep -E '^(/opt/homebrew|/usr/local)/' || true)"
  for dep in $deps; do
    real_dep="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$dep")"
    base="$(basename "$dep")"
    dest="$FRAMEWORKS_DIR/$base"
    if [ ! -f "$dest" ]; then
      cp -L "$real_dep" "$dest"
      chmod 755 "$dest"
      install_name_tool -id "@executable_path/../Frameworks/$base" "$dest"
      bundle_dylibs "$dest"
    fi
    install_name_tool -change "$dep" "@executable_path/../Frameworks/$base" "$target"
  done
}
bundle_dylibs "$BIN_PATH"

# Verify no Homebrew/usr-local paths remain
REMAINING="$(otool -L "$BIN_PATH" "$FRAMEWORKS_DIR"/*.dylib 2>/dev/null | grep -E '(/opt/homebrew|/usr/local)/' || true)"
if [ -n "$REMAINING" ]; then
  echo "Warning: remaining non-system dylib references:"
  echo "$REMAINING"
fi

# 3. Generate AppIcon.icns from assets/app-icon.png
echo "==> Generating AppIcon.icns..."
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
SRC_ICON="$APP_ROOT/assets/app-icon.png"
for sz in 16 32 128 256 512; do
  sips -z "$sz" "$sz" "$SRC_ICON" --out "$ICONSET/icon_${sz}x${sz}.png" >/dev/null
  sz2=$((sz * 2))
  sips -z "$sz2" "$sz2" "$SRC_ICON" --out "$ICONSET/icon_${sz}x${sz}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$RESOURCES_DIR/AppIcon.icns"
rm -rf "$(dirname "$ICONSET")"

# 4. Write Info.plist
cat > "$CONTENTS/Info.plist" << PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleDevelopmentRegion</key>
  <string>en</string>
  <key>CFBundleDisplayName</key>
  <string>${APP_NAME}</string>
  <key>CFBundleExecutable</key>
  <string>kino-player</string>
  <key>CFBundleIconFile</key>
  <string>AppIcon</string>
  <key>CFBundleIdentifier</key>
  <string>org.kino-player.kino-player</string>
  <key>CFBundleInfoDictionaryVersion</key>
  <string>6.0</string>
  <key>CFBundleName</key>
  <string>${APP_NAME}</string>
  <key>CFBundlePackageType</key>
  <string>APPL</string>
  <key>CFBundleShortVersionString</key>
  <string>${VERSION}</string>
  <key>CFBundleVersion</key>
  <string>${VERSION}</string>
  <key>LSApplicationCategoryType</key>
  <string>public.app-category.video</string>
  <key>LSMinimumSystemVersion</key>
  <string>14.0</string>
  <key>NSHighResolutionCapable</key>
  <true/>
  <key>NSSupportsAutomaticGraphicsSwitching</key>
  <true/>
  <key>CFBundleDocumentTypes</key>
  <array>
    <dict>
      <key>CFBundleTypeName</key>
      <string>Media File</string>
      <key>CFBundleTypeRole</key>
      <string>Viewer</string>
      <key>CFBundleTypeExtensions</key>
      <array>
        <string>mp4</string><string>mov</string><string>mkv</string><string>webm</string><string>ts</string>
        <string>avi</string><string>flv</string><string>asf</string><string>wmv</string>
        <string>mp3</string><string>flac</string><string>aac</string><string>m4a</string><string>ogg</string>
        <string>opus</string><string>wav</string><string>aiff</string><string>caf</string><string>ac3</string>
        <string>eac3</string><string>dts</string><string>wv</string><string>thd</string><string>mlp</string><string>wma</string>
        <string>mod</string><string>xm</string><string>s3m</string><string>it</string><string>mid</string><string>midi</string>
        <string>vgm</string><string>vgz</string><string>spc</string><string>nsf</string><string>nsfe</string><string>sid</string>
        <string>m3u8</string><string>m3u</string>
      </array>
    </dict>
  </array>
</dict>
</plist>
PLIST

# 5. Sign app bundle inside-out (Developer ID + Hardened Runtime when MACOS_SIGN_IDENTITY is set, otherwise ad-hoc)
SIGN_IDENTITY="${MACOS_SIGN_IDENTITY:--}"
echo "==> Code signing bundle (identity: ${SIGN_IDENTITY})..."
if [ "$SIGN_IDENTITY" = "-" ]; then
  for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
    [ -f "$dylib" ] && codesign --force --sign - "$dylib"
  done
  codesign --force --sign - "$BIN_PATH"
  codesign --force --sign - "$APP_BUNDLE"
else
  security find-identity -v -p codesigning
  for dylib in "$FRAMEWORKS_DIR"/*.dylib; do
    [ -f "$dylib" ] && codesign --force --options runtime --timestamp --sign "$SIGN_IDENTITY" "$dylib"
  done
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$BIN_PATH"
  codesign --force --options runtime --timestamp --entitlements "$ENTITLEMENTS" --sign "$SIGN_IDENTITY" "$APP_BUNDLE"
fi
codesign --verify --deep --strict --verbose=2 "$APP_BUNDLE"

# 6. Notarize & staple .app bundle when MACOS_NOTARY_PROFILE is set (e.g. "CI_NOTARY")
NOTARY_PROFILE="${MACOS_NOTARY_PROFILE:-}"
if [ -n "$NOTARY_PROFILE" ]; then
  echo "==> Submitting ${APP_NAME}.app for notarization (profile: ${NOTARY_PROFILE})..."
  NOTARY_ZIP="$(mktemp -d)/Kino-Player-notarize.zip"
  ditto -c -k --keepParent "$APP_BUNDLE" "$NOTARY_ZIP"
  xcrun notarytool submit "$NOTARY_ZIP" --keychain-profile "$NOTARY_PROFILE" --wait
  rm -rf "$(dirname "$NOTARY_ZIP")"
  echo "==> Stapling ${APP_NAME}.app..."
  xcrun stapler staple "$APP_BUNDLE"
fi

# 7. Create .zip archive (from the signed/stapled .app)
ZIP_PATH="$OUT_DIR/Kino-Player-${VERSION}-macos-${ARCH}.zip"
rm -f "$ZIP_PATH" "$ZIP_PATH.sha256"
echo "==> Creating $(basename "$ZIP_PATH")..."
ditto -c -k --sequesterRsrc --keepParent "$APP_BUNDLE" "$ZIP_PATH"
(cd "$OUT_DIR" && shasum -a 256 "$(basename "$ZIP_PATH")" > "$(basename "$ZIP_PATH").sha256")

# 8. Create .dmg disk image with Applications symlink
DMG_PATH="$OUT_DIR/Kino-Player-${VERSION}-macos-${ARCH}.dmg"
rm -f "$DMG_PATH" "$DMG_PATH.sha256"
echo "==> Creating $(basename "$DMG_PATH")..."
DMG_STAGE="$(mktemp -d)"
cp -R "$APP_BUNDLE" "$DMG_STAGE/"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "$APP_NAME" -srcfolder "$DMG_STAGE" -ov -format UDZO "$DMG_PATH" >/dev/null
rm -rf "$DMG_STAGE"

if [ "$SIGN_IDENTITY" != "-" ]; then
  echo "==> Signing $(basename "$DMG_PATH")..."
  codesign --force --timestamp --sign "$SIGN_IDENTITY" "$DMG_PATH"
fi

if [ -n "$NOTARY_PROFILE" ]; then
  echo "==> Submitting $(basename "$DMG_PATH") for notarization..."
  xcrun notarytool submit "$DMG_PATH" --keychain-profile "$NOTARY_PROFILE" --wait
  echo "==> Stapling $(basename "$DMG_PATH")..."
  xcrun stapler staple "$DMG_PATH"
fi

(cd "$OUT_DIR" && shasum -a 256 "$(basename "$DMG_PATH")" > "$(basename "$DMG_PATH").sha256")

echo "==> Done!"
ls -lh "$OUT_DIR"/Kino-Player-"${VERSION}"-macos-"${ARCH}".*
