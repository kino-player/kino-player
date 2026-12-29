#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "$0")" && pwd)"
APP_ROOT="$(cd -- "$SCRIPT_DIR/.." && pwd)"
VERSION="${1:-$(grep '^version:' "$APP_ROOT/shard.yml" | awk '{print $2}')}"
VERSION="${VERSION#v}"
ARCH="$(uname -m)"
OUT_DIR="${OUT_DIR:-$APP_ROOT/dist}"
PKG_NAME="Kino-Player-${VERSION}-linux-${ARCH}"
STAGE_DIR="$OUT_DIR/$PKG_NAME"

echo "==> Packaging Kino Player v${VERSION} (Linux ${ARCH})"

mkdir -p "$OUT_DIR"
rm -rf "$STAGE_DIR"
mkdir -p "$STAGE_DIR/bin" "$STAGE_DIR/share/applications" "$STAGE_DIR/share/icons/hicolor/512x512/apps"

# 1. Build release binary
(
  cd "$APP_ROOT"
  crystal build --release -Dexecution_context -o "$STAGE_DIR/bin/kino-player" main.cr
)
chmod +x "$STAGE_DIR/bin/kino-player"

# 2. Install icon and .desktop entry
cp "$APP_ROOT/assets/app-icon.png" "$STAGE_DIR/share/icons/hicolor/512x512/apps/kino-player.png"
cat > "$STAGE_DIR/share/applications/kino-player.desktop" << 'DESKTOP'
[Desktop Entry]
Type=Application
Name=Kino Player
Comment=Native media player with multi-track video/audio/subtitles and MilkDrop visualizations
Exec=kino-player %U
Icon=kino-player
Terminal=false
Categories=AudioVideo;Audio;Video;Player;
MimeType=video/mp4;video/quicktime;video/x-matroska;video/webm;video/mp2t;audio/mpeg;audio/flac;audio/aac;audio/ogg;audio/opus;audio/x-wav;audio/ac3;application/vnd.apple.mpegurl;
DESKTOP

# 3. Convenience user-level installer
cat > "$STAGE_DIR/install.sh" << 'INSTALL'
#!/usr/bin/env sh
set -eu
DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PREFIX="${PREFIX:-$HOME/.local}"
mkdir -p "$PREFIX/bin" "$PREFIX/share/applications" "$PREFIX/share/icons/hicolor/512x512/apps"
install -m 755 "$DIR/bin/kino-player" "$PREFIX/bin/kino-player"
install -m 644 "$DIR/share/applications/kino-player.desktop" "$PREFIX/share/applications/kino-player.desktop"
install -m 644 "$DIR/share/icons/hicolor/512x512/apps/kino-player.png" "$PREFIX/share/icons/hicolor/512x512/apps/kino-player.png"
echo "Installed Kino Player to $PREFIX"
INSTALL
chmod +x "$STAGE_DIR/install.sh"

# 4. Create tarball + sha256
TAR_PATH="$OUT_DIR/${PKG_NAME}.tar.gz"
rm -f "$TAR_PATH" "$TAR_PATH.sha256"
tar -C "$OUT_DIR" -czf "$TAR_PATH" "$PKG_NAME"
(cd "$OUT_DIR" && sha256sum "$(basename "$TAR_PATH")" > "$(basename "$TAR_PATH").sha256")
rm -rf "$STAGE_DIR"

echo "==> Done!"
ls -lh "$OUT_DIR/${PKG_NAME}".*
