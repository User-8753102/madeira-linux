# Construire le moteur iOS avec FEX `2a17283`

Depuis la racine d’obelisk-ios, avec Xcode, CMake et Ninja sur Mac arm64.
Utiliser un checkout dédié et un répertoire de compilation neuf.

```bash
repo="$PWD"
voile=/chemin/vers/voile
build=/chemin/vers/build
git clone https://github.com/Zagrios/voile-lkd.git "$voile"
git -C "$voile" checkout --detach 6748f96c995b0f4b54266ddbd9ff7040fa0651df
git -C "$voile" submodule update --init fex
git -C "$voile/fex" submodule update --init External/{fmt,range-v3,unordered_dense,xxhash,tracy,rpmalloc}
"$repo/voile-patches/2026-12-04/apply-2a17283.sh" "$voile"
```

Le script applique trois correctifs. FEX couvre les 31 fichiers du portage,
hors `External/`. fexdarwin et LKD incluent les adaptations iOS de décembre sur
`6748f96`. Le correctif LKD inclut le donneur de l’ADR-0042, le budget RAM (ADR-0026), le cache de résolution (ADR-0027) et les régions anonymes iOS de l’ADR-0045 (remplacé le 4/12 au soir : la première version de ce correctif avait perdu le budget RAM et le cache). Les correctifs
datés du 4 décembre sous `voile-lkd/` restent la recette de l’ancienne base
`9a210e6`.

```bash
ios=(-DCMAKE_SYSTEM_NAME=iOS -DCMAKE_SYSTEM_PROCESSOR=arm64
     -DCMAKE_OSX_SYSROOT=iphoneos -DCMAKE_OSX_ARCHITECTURES=arm64
     -DCMAKE_OSX_DEPLOYMENT_TARGET=17.4 -DCMAKE_BUILD_TYPE=Release)
cmake -G Ninja -S "$voile/fex" -B "$build/fex-ios" "${ios[@]}" \
  -DCMAKE_CXX_FLAGS=-DLKD_MONO_PROCESS=1 -DLKD_MONO_PROCESS:BOOL=ON \
  -DTUNE_CPU=none -DENABLE_LTO=OFF -DENABLE_FEX_ALLOCATOR=OFF \
  -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF \
  -DBUILD_FEXCONFIG=OFF -DENABLE_CCACHE=OFF -DENABLE_GDB_SYMBOLS=OFF \
  -DENABLE_OFFLINE_TELEMETRY=OFF -DOVERRIDE_VERSION=FEX-2a17283-ios \
  -DOVERRIDE_HASH=2a1728358a7025f7e0b016c01de039bd9614952e
cmake --build "$build/fex-ios" --target FEXCore FEXCore_Base JemallocDummy fmt xxhash cephes_128bit softfloat_3e

hello="$repo/ios/ObeliskHello"
cmake -G Ninja -S "$voile/lkd" -B "$build/lkd-ios" "${ios[@]}" \
  -DLKD_MONO_PROCESS=ON -DCMAKE_C_FLAGS="-I'$hello/compat'"
cmake --build "$build/lkd-ios" --target lkd
cmake -G Ninja -S "$hello/engine" -B "$build/fexdarwin-ios" "${ios[@]}" \
  -DVOILE_DIR="$voile" -DFEX_BUILD_DIR="$build/fex-ios"
cmake --build "$build/fexdarwin-ios"
```

Pour la construction du framework, `madeira` désigne le checkout
`User-8753102/madeira-linux` à `ad389a881ac21e8240c59a050cd9e38d39ac2ddb`
(branche `wine-linux-0.2.180`). `render` désigne les dépendances du rendu
de l’ADR-0043 (`neptune-ios` et `prefix-ios`), construites pour arm64 iOS
17.4 comme les autres objets liés.

```bash
cmake -G Ninja -S "$madeira/integration/ObeliskCore" -B "$build/core-ios" "${ios[@]}" \
  -DOBELISK_IOS_DIR="$repo/ios" -DOBELISK_BUILD_DIR="$build" \
  -DOBELISK_VOILE_DIR="$voile" -DOBELISK_DISPLAY_DIR="$hello/App" \
  -DOBELISK_RENDER_DIR="$render"
cmake --build "$build/core-ios"
```
