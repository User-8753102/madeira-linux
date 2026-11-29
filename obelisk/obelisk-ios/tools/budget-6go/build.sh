#!/bin/bash
set -euo pipefail
export PATH="/opt/homebrew/bin:$PATH"
W=/tmp/obelisk-6go
cmake -G Ninja -S $W/fex -B $W/fex-on -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++   -DENABLE_LTO=OFF -DENABLE_FEX_ALLOCATOR=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF -DBUILD_FEXCONFIG=OFF   -DENABLE_CCACHE=OFF -DENABLE_GDB_SYMBOLS=OFF -DENABLE_ASSERTIONS=OFF -DENABLE_OFFLINE_TELEMETRY=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_DISABLE_FIND_PACKAGE_fmt=TRUE -DCMAKE_DISABLE_FIND_PACKAGE_xxhash=TRUE   -DCMAKE_CXX_FLAGS=-DLKD_MONO_PROCESS=1 -DLKD_MONO_PROCESS:BOOL=ON   -DOVERRIDE_VERSION="$(grep -m1 OVERRIDE_VERSION /tmp/mono-main.H0uMfT/on/fex/CMakeCache.txt | cut -d= -f2)"   -DOVERRIDE_HASH="$(grep -m1 OVERRIDE_HASH /tmp/mono-main.H0uMfT/on/fex/CMakeCache.txt | cut -d= -f2)"
ninja -j 10 -C $W/fex-on FEXCore/Source/libFEXCore.a FEXCore/Source/libFEXCore_Base.a FEXCore/Source/libJemallocDummy.a External/fmt/libfmt.a External/xxhash/cmake_unofficial/libxxhash.a External/cephes/libcephes_128bit.a External/SoftFloat-3e/libsoftfloat_3e.a
cmake -G Ninja -S /tmp/obelisk-budget.Mztftq/fexdarwin-mesures -B $W/diagnostic-on -DCMAKE_BUILD_TYPE=Release -DFEX_ASSERTIONS=OFF -DFEX_SOURCE_DIR=$W/fex -DFEX_BUILD_DIR=$W/fex-on   -DLKD_DIR=/tmp/obelisk-rl-fork.IOGDLN/source/lkd -DLKD_LIB=/tmp/obelisk-rl-fork.IOGDLN/lkd-on/lib/liblkd.a -DLKD_MONO_PROCESS:BOOL=ON   -DCMAKE_C_COMPILER=/usr/bin/clang -DCMAKE_CXX_COMPILER=/usr/bin/clang++
ninja -j 10 -C $W/diagnostic-on
ls -la $W/diagnostic-on/fexdarwin-run
