#!/usr/bin/env bash
# Pruebas del motor (Rust) y de la parte de Swift que no depende de la UI:
# modelo, perfiles, reglas y el puente Swift ↔ Rust. Corre en macOS y en Linux.
set -euo pipefail
cd "$(dirname "$0")/.."
cargo test --release --manifest-path engine/Cargo.toml
cargo build --release --manifest-path engine/Cargo.toml
SRC=app/Sources/LunaEQ
mkdir -p build
swiftc -O -swift-version 5 -I app/Sources/CLunaDSP \
  $SRC/Model/Profile.swift $SRC/Model/Pen.swift $SRC/Model/L10n.swift $SRC/Model/ProfileStore.swift \
  $SRC/Audio/DSP.swift $SRC/UI/EditorState.swift tests/core/main.swift \
  -L engine/target/release -lluna_dsp -o build/core_test
HOME="$(mktemp -d)" ./build/core_test
