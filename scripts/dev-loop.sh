#!/usr/bin/env bash
# Bucle de compilación para trabajar junto con Claude.
# Se deja corriendo en la Terminal. Cuando aparece el archivo .build-request
# (lo crea Claude), compila o abre la app y deja el resultado en build.log,
# build.status y run.log, que Claude lee. Ctrl+C para salir.
cd "$(dirname "$0")/.."
export PATH="$HOME/.cargo/bin:/opt/homebrew/bin:/usr/local/bin:$PATH"

echo "▸ Revisando herramientas…"
if ! xcode-select -p >/dev/null 2>&1; then
  echo "Faltan las Command Line Tools de Xcode: se abre el instalador. Termina la instalación y vuelve a correr este script."
  xcode-select --install
  exit 1
fi
if ! command -v cargo >/dev/null 2>&1; then
  echo "Instalando Rust (rustup)…"
  curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --profile minimal
  . "$HOME/.cargo/env"
fi
rustup target add aarch64-apple-darwin >/dev/null 2>&1 || true

echo "ready $(date)" > build.status
echo "✓ Listo. Esperando pedidos de Claude (Ctrl+C para salir)…"
while true; do
  if [ -f .build-request ]; then
    action="$(cat .build-request)"
    rm -f .build-request
    echo "▸ $(date +%H:%M:%S) $action"
    echo "running $action $(date)" > build.status
    {
      echo "== $(date) · acción: $action"
      sw_vers; uname -m
      swift --version 2>&1 | head -2
      cargo --version
      case "$action" in
        test) ./scripts/test-core.sh ;;
        build|run) ./scripts/build.sh ;;
        install) ./scripts/build.sh --install ;;
        stop) pkill -x LunaEQ; true ;;
        open) touch .open-only; ./scripts/build.sh ;;
        *) echo "acción desconocida" ;;
      esac
    } > build.log 2>&1
    code=$?
    if [ "$action" = run ] && [ $code -eq 0 ]; then
      pkill -x LunaEQ 2>/dev/null; sleep 1
      : > run.log
      open --stdout "$PWD/run.log" --stderr "$PWD/run.log" "build/Luna EQ.app"
    fi
    echo "done $action $code $(date)" > build.status
    echo "  → código $code"
  fi
  sleep 2
done
