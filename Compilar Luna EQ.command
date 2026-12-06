#!/usr/bin/env bash
# Doble clic: abre la Terminal y deja corriendo el bucle de compilación de Luna EQ.
cd "$(dirname "$0")"
exec ./scripts/dev-loop.sh
