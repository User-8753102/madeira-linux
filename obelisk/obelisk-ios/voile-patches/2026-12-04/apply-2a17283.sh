#!/bin/sh
# Prépare voile-lkd et son sous-module pour construire le moteur iOS mono.
set -eu

patches=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
voile=$(CDPATH= cd -- "${1:?Indiquer le checkout voile-lkd avec le sous-module fex initialisé}" && pwd)
fex="$voile/fex"

check_revision() {
    actual=$(git -C "$1" rev-parse --verify HEAD)
    if [ "$actual" != "$2" ]; then
        printf 'Révision inattendue dans %s (attendu %s, trouvé %s).\n' "$1" "$2" "$actual" >&2
        exit 1
    fi
}

check_revision "$voile" 6748f96c995b0f4b54266ddbd9ff7040fa0651df
check_revision "$fex" 2a1728358a7025f7e0b016c01de039bd9614952e

git -C "$voile" apply --check --index "$patches/fexdarwin-ios-6748f96.patch" "$patches/lkd-ios-6748f96.patch"
git -C "$fex" apply --check --index "$patches/fex-ios-2a17283.patch"
git -C "$voile" apply --index "$patches/fexdarwin-ios-6748f96.patch" "$patches/lkd-ios-6748f96.patch"
git -C "$fex" apply --index "$patches/fex-ios-2a17283.patch"
