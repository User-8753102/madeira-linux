#!/bin/sh
# Consistent, isolated FEXCore + LKD + host build; never changes the installed engine.
set -eu
src=$(CDPATH= cd -- "${1:?source checkout}" && pwd)
build=${2:?absolute build directory}
mode=${3:-ON}
audit=${4:-OFF}
case "$mode" in
  ON) fex_flags=-DLKD_MONO_PROCESS=1 ;;
  OFF) fex_flags= ;;
  *) echo 'mode must be ON or OFF' >&2; exit 2 ;;
esac
case "$build" in /*) ;; *) echo 'build directory must be absolute' >&2; exit 2;; esac
cmake -G Ninja -S "$src/lkd" -B "$build/lkd" -DCMAKE_BUILD_TYPE=Release -DLKD_MONO_PROCESS:BOOL="$mode" -DLKD_PROCESS_AUDIT="$audit"
cmake --build "$build/lkd" --target lkd -j "${JOBS:-4}"
cmake -G Ninja -S "$src/fex" -B "$build/fex" -DCMAKE_BUILD_TYPE=Release \
  -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++ \
  -DCMAKE_CXX_FLAGS="$fex_flags" \
  -DENABLE_LTO=OFF -DENABLE_FEX_ALLOCATOR=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF \
  -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF -DBUILD_FEXCONFIG=OFF -DENABLE_CCACHE=OFF \
  -DENABLE_GDB_SYMBOLS=OFF -DENABLE_ASSERTIONS=OFF -DENABLE_OFFLINE_TELEMETRY=OFF \
  -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_DISABLE_FIND_PACKAGE_fmt=TRUE \
  -DCMAKE_DISABLE_FIND_PACKAGE_xxhash=TRUE -DLKD_MONO_PROCESS:BOOL="$mode"
cmake --build "$build/fex" --target FEXCore FEXCore_Base JemallocDummy cephes_128bit softfloat_3e fmt xxhash -j "${JOBS:-4}"
cmake -G Ninja -S "$src/fexdarwin" -B "$build/host" -DCMAKE_BUILD_TYPE=Release \
  -DFEX_ASSERTIONS=OFF -DFEX_SOURCE_DIR="$src/fex" -DFEX_BUILD_DIR="$build/fex" \
  -DLKD_DIR="$src/lkd" -DLKD_LIB="$build/lkd/lib/liblkd.a" -DLKD_MONO_PROCESS:BOOL="$mode" \
  -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++
cmake --build "$build/host" -j "${JOBS:-4}"
