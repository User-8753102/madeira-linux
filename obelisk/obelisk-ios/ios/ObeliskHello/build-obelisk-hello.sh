#!/usr/bin/env bash
# ObeliskHello (J3.1) : construit FEXCore, LKD et fexdarwin pour iphoneos, le témoin x86-64,
# copie le petit rootfs invité depuis l'environnement Linux d'Obelisk, puis génère le projet Xcode.
#
#   build-obelisk-hello.sh VOILE BUILD [RUNTIME_ROOT]
#
# VOILE : checkout voile-lkd 9a210e6, avec fex à fa0eef3 et ses sous-modules fmt, range-v3,
#         unordered_dense, xxhash, tracy, rpmalloc. Le script y applique les patches s'il est propre.
# BUILD : dossier de compilation (hors dépôt).
# RUNTIME_ROOT : rootfs Linux d'Obelisk (Debian), source de dash, true, uname, cat et glibc.
#         Défaut : ~/Library/Application Support/com.zagrios.obelisk/Voile/v26.3.0-24/linux/root
# Patches privés, usage éducatif : jamais proposés à FEX ni à voile-lkd.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
voile="$(cd "${1:?checkout voile-lkd}" && pwd)"
mkdir -p "${2:?dossier de compilation}"
build="$(cd "$2" && pwd)"
runtime="${3:-$HOME/Library/Application Support/com.zagrios.obelisk/Voile/v26.3.0-24/linux/root}"

vrev=9a210e623bc38a67904b36a040304d0ae9ff72f2; frev=fa0eef3cb385763d253d92281f3bb0c2056d96eb
git -C "$voile" merge-base --is-ancestor "$vrev" HEAD || { echo "voile-lkd attendu : 9a210e6" >&2; exit 1; }
git -C "$voile/fex" merge-base --is-ancestor "$frev" HEAD || { echo "FEX attendu : fa0eef3" >&2; exit 1; }

# 1. Patches : J1.6 + mono + tranches + fichier swap (slots/lkd/apply.sh), FexHello iOS, puis ObeliskHello.
# Appliqués seulement sur un checkout propre aux révisions exactes ; sinon supposés déjà appliqués.
if [[ "$(git -C "$voile" rev-parse HEAD)" == "$vrev" && "$(git -C "$voile/fex" rev-parse HEAD)" == "$frev" ]] &&
   git -C "$voile" diff --quiet HEAD -- lkd fexdarwin && git -C "$voile/fex" diff --quiet HEAD; then
    sh "$repo/slots/lkd/apply.sh" "$voile"
    for p in fex-cmake-iphoneos fex-allocator-ios fex-entropie-apple fex-icache-apple fex-jitwritescope-apple fex-arene-rxrw; do
        git -C "$voile/fex" apply "$repo/ios/FexHello/$p.patch"
    done
    git -C "$voile" apply "$here/voile-ios.patch"
    git -C "$voile" apply "$here/fexdarwin-recensement-regions.patch"
    git -C "$voile/fex" apply "$here/fex-arene-free.patch"
    git -C "$voile/fex" apply "$here/fex-arene-recyclage.patch"
else
    echo "Sources déjà modifiées : patches supposés appliqués." >&2
fi
# Les correctifs JIT s'appliquent aussi à un checkout ayant déjà les patches de la suite 16.
for patch in fex-jit-futex-park fex-jit-release-block-links; do
    patch_path="$here/$patch.patch"
    if ! git -C "$voile/fex" apply --reverse --check "$patch_path" 2>/dev/null; then
        git -C "$voile/fex" apply "$patch_path"
    fi
done

cc="$(xcrun --find clang)"; cxx="$(xcrun --find clang++)"
ios=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64 -DCMAKE_OSX_SYSROOT=iphoneos
     -DCMAKE_OSX_ARCHITECTURES=arm64 -DCMAKE_OSX_DEPLOYMENT_TARGET=17.0 -DCMAKE_BUILD_TYPE=Release
     -DCMAKE_C_COMPILER="$cc" -DCMAKE_CXX_COMPILER="$cxx")

# 2. FEXCore (mono : mêmes définitions que fexdarwin).
cmake -G Ninja -S "$voile/fex" -B "$build/fex-ios" "${ios[@]}" \
    -DCMAKE_CXX_FLAGS=-DLKD_MONO_PROCESS=1 -DLKD_MONO_PROCESS=ON \
    -DTUNE_CPU=none -DENABLE_LTO=OFF -DENABLE_FEX_ALLOCATOR=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF \
    -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF -DBUILD_FEXCONFIG=OFF -DENABLE_CCACHE=OFF -DENABLE_GDB_SYMBOLS=OFF \
    -DENABLE_OFFLINE_TELEMETRY=OFF -DOVERRIDE_VERSION=FEX-fa0eef3-ios-hello \
    -DOVERRIDE_HASH=fa0eef3cb385763d253d92281f3bb0c2056d96eb
cmake --build "$build/fex-ios" --target FEXCore FEXCore_Base JemallocDummy fmt xxhash cephes_128bit softfloat_3e

# 3. LKD (mono, tranches, fichier swap), avec les en-têtes de compatibilité iOS.
cmake -G Ninja -S "$voile/lkd" -B "$build/lkd-ios" "${ios[@]}" -DLKD_MONO_PROCESS=ON -DCMAKE_C_FLAGS="-I'$here/compat'"
cmake --build "$build/lkd-ios" --target lkd

# 4. fexdarwin en bibliothèque statique.
cmake -G Ninja -S "$here/engine" -B "$build/fexdarwin-ios" "${ios[@]}" -DVOILE_DIR="$voile" -DFEX_BUILD_DIR="$build/fex-ios"
cmake --build "$build/fexdarwin-ios"

# 5. Fichiers invités : témoin statique et petit rootfs Debian (dash, coreutils, glibc). Non commités.
guest="$here/build/guestfiles"
rm -rf "$guest"; mkdir -p "$guest"
clang --target=x86_64-linux-gnu -O2 -ffreestanding -fno-stack-protector -fno-builtin -nostdlib -fno-pic \
    -c "$here/guest/obtest.c" -o "$build/obtest.o"
"${LD_LLD:-ld.lld}" -m elf_x86_64 -z max-page-size=16384 -static -e _start -o "$guest/obtest" "$build/obtest.o"
for b in dash true uname cat; do cp "$runtime/usr/bin/$b" "$guest/"; done
for l in libc.so.6 ld-linux-x86-64.so.2 libm.so.6 libgcc_s.so.1 \
         libfreetype.so.6 libz.so.1 libbz2.so.1.0 libpng16.so.16 libbrotlidec.so.1 libbrotlicommon.so.1; do
    cp -L "$runtime/usr/lib/x86_64-linux-gnu/$l" "$guest/"
done
# Lanceur invité de Rocket League (lot 5).
cp "$here/guest/rl-launch.sh" "$guest/rl-launch.sh"
# Wine Linux d'Obelisk (J3.2, J3.3), monté en lecture seule à /opt/wine.
cp -a "$runtime/../wine" "$guest/wine"
{
    echo "Fichiers invités copiés depuis $runtime"
    echo "wine $( (LC_ALL=C strings "$guest/wine/lib/wine/x86_64-unix/ntdll.so" | grep -E '^wine-[0-9]' | head -1) || true)"
    for p in dash coreutils libc6 libgcc-s1 libfreetype6 zlib1g libbz2-1.0 libpng16-16t64 libbrotli1; do
        f="$runtime/usr/share/doc/$p/changelog.Debian.gz"
        [[ -f "$f" ]] && echo "$p $(gzip -dc "$f" | head -1)"
    done
} > "$guest/PROVENANCE.txt"

# 6. Réglages Xcode et projet.
libs=(
    "$build/fexdarwin-ios/libfexdarwin_ios.a"
    "$build/fex-ios/FEXCore/Source/libFEXCore.a" "$build/fex-ios/FEXCore/Source/libFEXCore_Base.a"
    "$build/fex-ios/FEXCore/Source/libJemallocDummy.a" "$build/fex-ios/External/fmt/libfmt.a"
    "$build/fex-ios/External/xxhash/cmake_unofficial/libxxhash.a" "$build/fex-ios/External/cephes/libcephes_128bit.a"
    "$build/fex-ios/External/SoftFloat-3e/libsoftfloat_3e.a"
)
includes=("$here/App" "$repo/ios/FexHello/App" "$voile/wsd" "$voile/input" "$voile/fex/FEXCore/include" "$build/fex-ios/include"
          "$build/fex-ios/generated" "$voile/fex/External/fmt/include" "$voile/fex/External/unordered_dense/include"
          "$voile/fex/FEXHeaderUtils")
defs=(ARCHITECTURE_arm64=1 FEX_DARWIN=1 FEX_DISABLE_TELEMETRY=1 FEX_IOS=1 JIT_ARM64 LKD_MONO_PROCESS=1
      FEX_HAS_PRESERVE_ALL_ATTR=1 'FEX_PRESERVE_ALL_ATTR=__attribute__((preserve_all))'
      FEXCORE_HAS_PRESERVE_ALL_ATTR=1 'FEXCORE_PRESERVE_ALL_ATTR=__attribute__((preserve_all))')
{
    printf 'HEADER_SEARCH_PATHS = $(inherited)'; printf ' "%s"' "${includes[@]}"; printf '\n'
    printf 'OTHER_CPLUSPLUSFLAGS = $(inherited)'; printf ' "-D%s"' "${defs[@]}"; printf '\n'
    printf 'OTHER_LDFLAGS = $(inherited) -lc++'; printf ' "%s"' "${libs[@]}"
    printf ' "-Wl,-force_load,%s"\n' "$build/lkd-ios/lib/liblkd.a"
} > "$here/build/ObeliskHello.xcconfig"
cd "$here"
xcodegen generate --spec app.yml
echo "Projet prêt : $here/ObeliskHello.xcodeproj"
