#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
version=0.0.23
compiler="$PWD/.toolchain/toolchains/v$version/blood"
if [[ -x "$compiler" ]]; then "$compiler" --version; exit; fi
tmp="$(mktemp -d)"
trap 'rm -rf -- "$tmp"' EXIT
curl -q --proto '=https' --tlsv1.2 -fsSL "https://raw.githubusercontent.com/anomalyco/blood/v$version/tools/install/install.sh" -o "$tmp/install.sh"
# Pinned official installer validates the release SHA-256 and archive member paths.
sh "$tmp/install.sh" --version "$version" --root "$PWD/.toolchain" --no-default
"$compiler" --version
