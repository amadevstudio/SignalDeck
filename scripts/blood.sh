#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
export BLOOD_TOOLCHAIN=local
export BLOOD_CACHE_DIR="$HOME/Library/Caches/SignalDeck/blood"
export BLOOD_PKG_CACHE="$BLOOD_CACHE_DIR/pkgs"
exec "$PWD/.toolchain/toolchains/v0.0.23/blood" "$@"
