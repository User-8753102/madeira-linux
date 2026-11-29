#!/usr/bin/env bash
# Contrôle de compilation hors Mac : compile FEXCore pour Linux arm64 (clang croisé) avec le
# mode GuestBase forcé, pour compiler les chemins FEX_GUEST_BASE (Darwin) et le mode tranches.
# Ne produit pas un moteur utilisable : seulement la preuve que le patch compile.
# Prérequis : clang, lld, ninja, cmake, sysroot aarch64-linux-gnu (libc6-dev-arm64-cross).
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fex="${1:?Checkout FEX fa0eef3 dédié (sera modifié)}"
out="${2:?Dossier de build}"
"$here/apply.sh" "$fex"
git -C "$fex" submodule update --init External/{fmt,range-v3,unordered_dense,xxhash,tracy,rpmalloc} Source/Common/cpp-optparse
for f in FEXCore/include/FEXCore/Utils/GuestBase.h FEXCore/Source/Interface/Core/ArchHelpers/Arm64Emitter.h FEXCore/Source/Interface/Core/ArchHelpers/Arm64Emitter.cpp; do
    sed -i 's/^\(\s*\)#ifdef __APPLE__$/\1#if defined(__APPLE__) || defined(FEX_FORCE_GUEST_BASE)/' "$fex/$f"
done
tc="$out/aarch64.cmake"
mkdir -p "$out"
cat > "$tc" <<'TC'
set(CMAKE_SYSTEM_NAME Linux)
set(CMAKE_SYSTEM_PROCESSOR aarch64)
set(CMAKE_C_COMPILER clang)
set(CMAKE_CXX_COMPILER clang++)
set(CMAKE_C_COMPILER_TARGET aarch64-linux-gnu)
set(CMAKE_CXX_COMPILER_TARGET aarch64-linux-gnu)
set(CMAKE_FIND_ROOT_PATH /usr/aarch64-linux-gnu)
set(CMAKE_FIND_ROOT_PATH_MODE_PROGRAM NEVER)
set(CMAKE_FIND_ROOT_PATH_MODE_LIBRARY ONLY)
set(CMAKE_FIND_ROOT_PATH_MODE_INCLUDE ONLY)
TC
cmake -G Ninja -S "$fex" -B "$out" -DCMAKE_TOOLCHAIN_FILE="$tc" -DCMAKE_BUILD_TYPE=Release \
    -DCMAKE_CXX_FLAGS=-DFEX_FORCE_GUEST_BASE -DTUNE_CPU=none -DENABLE_LTO=OFF -DBUILD_TESTING=OFF \
    -DBUILD_THUNKS=OFF -DBUILD_FEXCONFIG=OFF -DENABLE_CCACHE=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF \
    -DENABLE_FEX_ALLOCATOR=OFF -DENABLE_OFFLINE_TELEMETRY=OFF -DOVERRIDE_VERSION=check \
    -DOVERRIDE_HASH=fa0eef3cb385763d253d92281f3bb0c2056d96eb
ninja -C "$out" FEXCore
syms="$(nm -C "$out/FEXCore/Source/CMakeFiles/FEXCore_object.dir/Interface/Core/JIT/MemoryOps.cpp.o")"
grep -q GuestSlotTable <<<"$syms"
echo "FEXCore compile avec le mode tranches"
