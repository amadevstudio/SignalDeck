#!/bin/sh
set -eu
cd "$(dirname "$0")"
build_dir=${1:-.build}
mkdir -p "$build_dir"
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.2 \
    sd-audio-tap.m hal.m audio_logic.c tap_logic.c -framework Foundation -framework CoreAudio \
    -Wl,-sectcreate,__TEXT,__info_plist,tap-info.plist -o "$build_dir/sd-audio-tap"
