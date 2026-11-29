#!/bin/bash
# Construit les dépendances du rendu dans un dossier de build isolé.
set -euo pipefail
if [ "$#" -ne 5 ]; then
    echo "usage: $0 SOURCE_NEPTUNE SOURCE_DXMT LLVM_IOS_BUILD LLVM_SOURCE BUILD" >&2
    exit 2
fi
here=$(cd "$(dirname "$0")" && pwd)
neptune=$(cd "$1" && pwd)
dxmt=$(cd "$2" && pwd)
llvm_build=$(cd "$3" && pwd)
llvm_src=$(cd "$4" && pwd)
mkdir -p "$5"
build=$(cd "$5" && pwd)

prepare_source() {
    local source=$1 target=$2 revision=$3 patch=$4
    if [ ! -d "$target/.git" ]; then
        git clone --shared --no-checkout "$source" "$target"
        git -C "$target" checkout --detach "$revision"
        git -C "$target" submodule update --init --recursive
    fi
    [ "$(git -C "$target" rev-parse HEAD)" = "$revision" ] || exit 1
    if ! git -C "$target" apply --reverse --check "$patch" 2>/dev/null; then
        git -C "$target" apply "$patch"
    fi
}
prepare_source "$neptune" "$build/neptune" b1bddb544a413c6106bc19a7b13f76dee6a71ac7 "$here/neptune-embedded.patch"
prepare_source "$dxmt" "$build/dxmt" a69fd3e089b53b664111543e73e9b3ad3d99c045 "$here/dxmt-ios-native.patch"

cat > "$build/ios.cross" <<CROSS
[binaries]
c = ['xcrun', '--sdk', 'iphoneos', 'clang']
cpp = ['xcrun', '--sdk', 'iphoneos', 'clang++']
objc = ['xcrun', '--sdk', 'iphoneos', 'clang']
ar = ['xcrun', '--sdk', 'iphoneos', 'ar']
strip = ['xcrun', '--sdk', 'iphoneos', 'strip']
pkg-config = 'pkg-config'
[host_machine]
system = 'darwin'
cpu_family = 'aarch64'
cpu = 'arm64'
endian = 'little'
[properties]
needs_exe_wrapper = true
[built-in options]
c_args = ['-target', 'arm64-apple-ios27.2']
c_link_args = ['-target', 'arm64-apple-ios27.2']
cpp_args = ['-target', 'arm64-apple-ios27.2', '-I$llvm_src/include']
cpp_link_args = ['-target', 'arm64-apple-ios27.2']
objc_args = ['-target', 'arm64-apple-ios27.2']
objc_link_args = ['-target', 'arm64-apple-ios27.2']
CROSS

archive="$build/libepoxy-1.5.10.tar.xz"
if [ ! -f "$archive" ]; then
    curl -fL -o "$archive" https://download.gnome.org/sources/libepoxy/1.5/libepoxy-1.5.10.tar.xz
fi
echo "072cda4b59dd098bba8c2363a6247299db1fa89411dc221c8b81b8ee8192e623  $archive" | shasum -a 256 -c
if [ ! -d "$build/libepoxy-1.5.10" ]; then tar -xJf "$archive" -C "$build"; fi

setup() {
    local output=$1 source=$2
    shift 2
    if [ ! -f "$output/build.ninja" ]; then
        meson setup "$output" "$source" --cross-file "$build/ios.cross" --buildtype=release "$@"
    fi
}

setup "$build/epoxy-ios" "$build/libepoxy-1.5.10" --prefix="$build/prefix-ios" \
    -Dtests=false -Dglx=no -Degl=no -Dx11=false -Ddefault_library=static
meson compile -j "${JOBS:-6}" -C "$build/epoxy-ios"
meson install -C "$build/epoxy-ios"
PKG_CONFIG_LIBDIR="$build/prefix-ios/lib/pkgconfig" setup "$build/neptune-ios" "$build/neptune/virglrenderer" \
    -Dneptune=true -Dvenus=false -Dvtest=true -Drender-server-mode=thread -Drender-server-worker=thread \
    -Dtests=false -Dcheck-gl-errors=false -Ddefault_library=static
meson compile -j "${JOBS:-6}" -C "$build/neptune-ios"

setup "$build/dxmt-ios" "$build/dxmt" -Dnative_llvm_path="$llvm_build"
meson compile -j "${JOBS:-6}" -C "$build/dxmt-ios" dxmt-native

"$here/package-render.sh" "$build/neptune-ios" "$build/prefix-ios" "$build/dxmt-ios/src/dxmt-native/libdxmt-native.dylib"
