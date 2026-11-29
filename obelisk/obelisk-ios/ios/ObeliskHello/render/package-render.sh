#!/bin/bash
# Prépare le projet Xcode à partir des builds iOS Neptune et DXMT déjà compilés.
set -euo pipefail
if [ "$#" -ne 3 ]; then
    echo "usage: $0 BUILD_NEPTUNE_IOS PREFIX_EPOXY_IOS LIBDXMT_NATIVE_IOS" >&2
    exit 2
fi
neptune=$(cd "$1" && pwd)
epoxy=$(cd "$2" && pwd)
dxmt=$3
windows=${OBH_VOILE_WINDOWS:-"$HOME/Library/Application Support/com.zagrios.obelisk/Voile/v26.3.0-24/linux/windows"}
here=$(cd "$(dirname "$0")/.." && pwd)
framework="$here/build/DXMTNative.framework"
mkdir -p "$framework"
cp "$dxmt" "$framework/DXMTNative"
install_name_tool -id @rpath/DXMTNative.framework/DXMTNative "$framework/DXMTNative"
cat > "$framework/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
    <key>CFBundleExecutable</key><string>DXMTNative</string>
    <key>CFBundleIdentifier</key><string>com.obelisk.hello.dxmt-native</string>
    <key>CFBundleInfoDictionaryVersion</key><string>6.0</string>
    <key>CFBundlePackageType</key><string>FMWK</string>
    <key>CFBundleShortVersionString</key><string>0.1</string>
    <key>CFBundleVersion</key><string>1</string>
    <key>MinimumOSVersion</key><string>27.2</string>
</dict></plist>
PLIST

# Meson place la table des formats générée dans la cible vtest, à côté des archives.
libs=(
    "$neptune/vtest/virgl_test_server.p/meson-generated_.._.._src_gallium_u_format_table.c.o"
    "$neptune/vtest/libvtest.a" "$neptune/src/libvirglrenderer.a" "$neptune/src/libvirgl.a"
    "$neptune/src/gallium/libgallium.a" "$neptune/src/mesa/libmesa.a" "$epoxy/lib/libepoxy.a"
)
for path in "${libs[@]}"; do [ -f "$path" ] || { echo "Fichier absent : $path" >&2; exit 1; }; done
{
    echo '#include "ObeliskHello.xcconfig"'
    printf 'OTHER_LDFLAGS = $(inherited) -framework Metal -framework Foundation'
    printf ' "%s"' "${libs[@]}"
    printf '\n'
} > "$here/build/ObeliskHelloRender.xcconfig"

triangle="$here/build/guestfiles/triangle"
mkdir -p "$triangle"
cp "$windows/d3d11.dll" "$windows/dxgi.dll" "$triangle/"
"${MINGW_CC:-x86_64-w64-mingw32-gcc}" -O2 "$here/guest/triangle.c" -ld3d11 -ldxgi -ld3dcompiler_47 -luuid -mconsole \
    -o "$triangle/triangle.exe"
cd "$here"
xcodegen generate --spec app-render.yml
