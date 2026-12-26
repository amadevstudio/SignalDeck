#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ ! -x build/SignalDeck.app/Contents/MacOS/SignalDeck ]]; then ./build.sh; fi
open -a "$PWD/build/SignalDeck.app"
