#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
platform="${1:?Indiquer macos ou iphoneos}"
source_dir="$(cd "${2:?Indiquer un checkout FEX dédié}" && pwd)"
mkdir -p "${3:?Indiquer le dossier de compilation}"
build_dir="$(cd "$3" && pwd)"
revision=fa0eef3cb385763d253d92281f3bb0c2056d96eb
if [[ "$(git -C "$source_dir" rev-parse HEAD)" != "$revision" ]]; then
    echo "Révision FEX attendue : $revision" >&2
    exit 1
fi

for patch in "$here/../../patches/j16/fex.patch" "$here/fex-arene-rxrw.patch"; do
    if ! git -C "$source_dir" apply --reverse --check "$patch" 2>/dev/null; then
        git -C "$source_dir" apply "$patch"
    fi
done

targets=(FEXCore FEXCore_Base JemallocDummy fmt xxhash cephes_128bit softfloat_3e)
libraries=(
    FEXCore/Source/libFEXCore.a
    FEXCore/Source/libFEXCore_Base.a
    FEXCore/Source/libJemallocDummy.a
    External/fmt/libfmt.a
    External/xxhash/cmake_unofficial/libxxhash.a
    External/cephes/libcephes_128bit.a
    External/SoftFloat-3e/libsoftfloat_3e.a
)
includes=(
    "$source_dir/FEXCore/include"
    "$build_dir/include"
    "$build_dir/generated"
    "$source_dir/External/fmt/include"
    "$source_dir/External/unordered_dense/include"
    "$source_dir/FEXHeaderUtils"
    "$source_dir/CodeEmitter"
)
definitions=(
    ARCHITECTURE_arm64=1 FEX_DARWIN=1 FEX_DISABLE_TELEMETRY=1
    FEX_HAS_PRESERVE_ALL_ATTR=1 'FEX_PRESERVE_ALL_ATTR=__attribute__((preserve_all))'
    FEXCORE_HAS_PRESERVE_ALL_ATTR=1 'FEXCORE_PRESERVE_ALL_ATTR=__attribute__((preserve_all))'
    JIT_ARM64 _LARGEFILE64_SOURCE
)

case "$platform" in
macos)
    git -C "$source_dir" submodule update --init External/{fmt,range-v3,unordered_dense,xxhash,tracy,rpmalloc}
    cmake -G Ninja -S "$source_dir" -B "$build_dir" \
        -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 -DCMAKE_BUILD_TYPE=Release \
        -DCMAKE_DISABLE_FIND_PACKAGE_fmt=ON -DCMAKE_DISABLE_FIND_PACKAGE_xxhash=ON \
        -DTUNE_CPU=none -DENABLE_LTO=OFF -DENABLE_FEX_ALLOCATOR=OFF \
        -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF \
        -DBUILD_FEXCONFIG=OFF -DENABLE_CCACHE=OFF -DENABLE_GDB_SYMBOLS=OFF \
        -DENABLE_OFFLINE_TELEMETRY=OFF -DOVERRIDE_VERSION=FEX-fa0eef3-macos -DOVERRIDE_HASH="$revision"
    ;;
iphoneos)
    "$here/probe-fexcore.sh" "$source_dir" "$build_dir"
    ;;
*)
    echo "Plateforme inconnue : $platform" >&2
    exit 1
    ;;
esac

"$here/build-hello.sh" "$build_dir"
if [[ "$platform" == macos ]]; then
    cmake --build "$build_dir" --target "${targets[@]}"
    xcrun clang -arch arm64 -mmacosx-version-min=15.0 -c "$here/App/CodeArena.c" -o "$build_dir/CodeArena.o"
    xcrun clang++ -arch arm64 -mmacosx-version-min=15.0 -std=c++20 -fno-exceptions \
        "${definitions[@]/#/-D}" "${includes[@]/#/-I}" "$here/HelloMac.cpp" "$here/App/HelloGuest.cpp" \
        "$build_dir/CodeArena.o" "${libraries[@]/#/$build_dir/}" -o "$build_dir/hello-mac"
else
    mkdir -p "$here/build"
    cp "$build_dir/hello" "$here/build/hello.elf"
    {
        printf 'HEADER_SEARCH_PATHS = $(inherited)'
        printf ' "%s"' "${includes[@]}"
        printf '\nOTHER_CPLUSPLUSFLAGS = $(inherited)'
        printf ' "-D%s"' "${definitions[@]}" FEX_IOS=1
        printf '\nOTHER_LDFLAGS = $(inherited)'
        printf ' "%s"' "${libraries[@]/#/$build_dir/}"
        printf '\n'
    } > "$here/build/FexHello.xcconfig"
    cd "$here"
    xcodegen generate --spec app.yml
    cmake --build "$build_dir" --target "${targets[@]}"
fi
