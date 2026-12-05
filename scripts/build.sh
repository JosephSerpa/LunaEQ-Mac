#!/usr/bin/env bash
# Compila Luna EQ para Mac (Apple Silicon) y arma build/Luna EQ.app.
#
# Requisitos: Xcode o las Command Line Tools (xcode-select --install) y Rust
# (https://rustup.rs) con el destino aarch64-apple-darwin.
#
# Uso:
#   ./scripts/build.sh            # compila y firma ad-hoc
#   SIGN_ID="Apple Development: Tu Nombre (XXXX)" ./scripts/build.sh
#                                 # firma con tu certificado: el permiso de audio no se pide en cada compilación
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"

echo "▸ Motor DSP (Rust)"
rustup target add aarch64-apple-darwin >/dev/null 2>&1 || true
cargo build --release --target aarch64-apple-darwin --manifest-path engine/Cargo.toml

echo "▸ App (Swift)"
swift build -c release --arch arm64 --package-path app

APP="$ROOT/build/Luna EQ.app"
BIN="$(swift build -c release --arch arm64 --package-path app --show-bin-path)/LunaEQ"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Fonts"
cp "$BIN" "$APP/Contents/MacOS/LunaEQ"
cp app/Resources/Info.plist "$APP/Contents/Info.plist"
cp app/Resources/Fonts/*.ttf "$APP/Contents/Resources/Fonts/"
[ -f app/Resources/AppIcon.icns ] && cp app/Resources/AppIcon.icns "$APP/Contents/Resources/"

echo "▸ Firma"
codesign --force --timestamp=none -s "${SIGN_ID:--}" "$APP"

echo "✓ Listo: $APP"
echo "  Ábrelo con:  open \"$APP\""
