#!/usr/bin/env bash
# Compila Luna EQ para Mac (Apple Silicon) y arma build/Luna EQ.app.
#
# Requisitos: las Command Line Tools de Xcode (xcode-select --install) y Rust
# (https://rustup.rs). No hace falta Xcode completo.
#
# Uso:
#   ./scripts/build.sh              # compila y firma ad-hoc
#   ./scripts/build.sh --install    # además la copia a ~/Applications y la abre
#   SIGN_ID="Apple Development: Tu Nombre (XXXX)" ./scripts/build.sh
#                                   # firma con tu certificado: el permiso de audio no se pide en cada compilación
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$(pwd)"
export PATH="$HOME/.cargo/bin:$PATH"

# Solo medir consumo (lo usa Claude con el bucle): RAM y CPU de Luna EQ, sin compilar.
if [ -f .stats-only ]; then
  rm -f .stats-only
  PID="$(pgrep -x LunaEQ | head -1)"
  [ -z "$PID" ] && { echo "Luna EQ no está corriendo"; exit 0; }
  echo "▸ ps"; ps -o pid,rss,%cpu,%mem,etime -p "$PID"
  echo "▸ footprint"; footprint "$PID" 2>&1 | grep -E 'Footprint|phys_footprint|TOTAL' | head -5
  echo "▸ top (3 muestras)"; top -l 3 -s 2 -pid "$PID" -stats pid,cpu,mem,threads 2>&1 | grep -E "^ *$PID" 
  exit 0
fi

# Solo abrir la versión instalada, sin compilar.
if [ -f .open-only ]; then
  rm -f .open-only
  open "$HOME/Applications/Luna EQ.app" && sleep 2 && echo "  procesos: $(pgrep -lx LunaEQ)"
  exit 0
fi

echo "▸ Entorno"
echo "  xcode-select: $(xcode-select -p 2>&1)"
ls /Applications 2>/dev/null | grep -i xcode | sed 's/^/  app: /' || true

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

# Instalar y abrir (con --install, o si existe .install-run, que usa scripts/dev-loop.sh).
if [ "${1:-}" = "--install" ] || [ -f .install-run ]; then
  rm -f .install-run
  pkill -x LunaEQ 2>/dev/null || true
  sleep 1
  mkdir -p "$HOME/Applications"
  # Respaldo de la versión instalada antes de reemplazarla (comprimida, para que no salga
  # duplicada en Launchpad). Se guardan las 3 últimas en ../Respaldos.
  if [ -d "$HOME/Applications/Luna EQ.app" ]; then
    BK="$ROOT/../Respaldos"
    mkdir -p "$BK"
    ditto -c -k --keepParent "$HOME/Applications/Luna EQ.app" "$BK/Luna EQ $(date +%Y-%m-%d_%H%M).zip"
    ls -1t "$BK"/Luna\ EQ\ *.zip 2>/dev/null | tail -n +4 | while read -r old; do rm -f "$old"; done
    echo "▸ Respaldo de la versión anterior en Respaldos/"
  fi
  rm -rf "$HOME/Applications/Luna EQ.app"
  cp -R "$APP" "$HOME/Applications/"
  echo "▸ Instalada en ~/Applications/Luna EQ.app"
  # Que macOS muestre una sola Luna EQ: se quita del registro la copia de compilación y se borra.
  LSREG=/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister
  "$LSREG" -u "$APP" 2>/dev/null || true
  rm -rf "$APP"
  touch "$ROOT/build/.metadata_never_index"
  "$LSREG" -f "$HOME/Applications/Luna EQ.app" 2>/dev/null || true
  open "$HOME/Applications/Luna EQ.app"
  sleep 4
  echo "  procesos: $(pgrep -lx LunaEQ || echo 'ninguno')"
fi

# Depuración: si existe .debug-run, abre el binario directo y guarda su salida en run-direct.log.
if [ -f .debug-run ]; then
  rm -f .debug-run
  pkill -x LunaEQ 2>/dev/null || true
  ( "$APP/Contents/MacOS/LunaEQ" > run-direct.log 2>&1; echo "salió con código $?" >> run-direct.log ) &
  sleep 6
fi
