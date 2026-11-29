#!/usr/bin/env bash
# Sonde de compilation uniquement. Le cache du fork reste celui de macOS.
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
fex="${1:?Indiquer un checkout FEX dédié à la sonde}"
out="${2:?Indiquer un répertoire de build neuf}"
rev=fa0eef3cb385763d253d92281f3bb0c2056d96eb
if [[ "$(git -C "$fex" rev-parse HEAD)" != "$rev" ]]; then
    echo "Révision FEX attendue : $rev" >&2
    exit 1
fi
for patch in fex-cmake-iphoneos.patch fex-entropie-apple.patch fex-jitwritescope-apple.patch fex-allocator-ios.patch fex-icache-apple.patch; do
    if ! git -C "$fex" apply --reverse --check "$here/$patch" 2>/dev/null; then
        git -C "$fex" apply "$here/$patch"
    fi
done
git -C "$fex" submodule update --init External/{fmt,range-v3,unordered_dense,xxhash,tracy,rpmalloc}
cmake -G Ninja -S "$fex" -B "$out" \
    -DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 \
    -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64 \
    -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_C_COMPILER="$(xcrun --find clang)" -DCMAKE_CXX_COMPILER="$(xcrun --find clang++)" \
    -DTUNE_CPU=none -DENABLE_LTO=OFF -DENABLE_FEX_ALLOCATOR=OFF \
    -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF \
    -DBUILD_FEXCONFIG=OFF -DENABLE_CCACHE=OFF -DENABLE_GDB_SYMBOLS=OFF \
    -DENABLE_OFFLINE_TELEMETRY=OFF -DOVERRIDE_VERSION=FEX-fa0eef3-ios -DOVERRIDE_HASH="$rev"
cmake --build "$out" --target FEXCore
