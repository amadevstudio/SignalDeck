#!/bin/sh
set -eu
cd "$(dirname "$0")"
build_dir=${1:-.build}
mkdir -p "$build_dir"
xcrun clang -O2 -Wall -Wextra -Werror -fobjc-arc -mmacosx-version-min=14.2 \
    sd-audio.m hal.m audio_logic.c mixer.c -framework AppKit -framework CoreAudio -framework AudioToolbox \
    -o "$build_dir/sd-audio"

./build-tap.sh "$build_dir"
