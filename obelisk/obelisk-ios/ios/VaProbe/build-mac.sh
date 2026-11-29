#!/usr/bin/env bash
# Construit le CLI macOS de VaProbe : ./build-mac.sh <dossier> puis <dossier>/vaprobe-mac
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:?Indiquer un dossier de sortie}"
mkdir -p "$out"
xcrun clang -arch arm64 -mmacosx-version-min=14.0 -O2 -Wall -Wextra -Werror \
    -I"$here/Sources" "$here/Sources/vaprobe.c" "$here/mac/main.c" -o "$out/vaprobe-mac"
