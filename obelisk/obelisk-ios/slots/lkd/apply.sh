#!/bin/sh
# Applique à un checkout voile-lkd 9a210e6 propre la couche LKD des tranches (ADR-0009), après
# J1.6 et le mono-processus. Copie slots/guest_slots.{c,h} dans lkd/src/mm (une seule source).
# Mode LKD seul (sans FEX) : LKD_ONLY=1 n'applique que les patches voile-lkd.
# Patch privé, usage éducatif, non proposé à voile-lkd.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src=${1:?checkout voile-lkd 9a210e6}
root="$here/../.."
[ "$(git -C "$src" rev-parse HEAD)" = 9a210e623bc38a67904b36a040304d0ae9ff72f2 ] || { echo 'Révision voile-lkd inattendue' >&2; exit 1; }
if [ "${LKD_ONLY:-0}" = 1 ]; then
    git -C "$src" apply "$root/patches/j16/voile-lkd.patch"
    git -C "$src" apply "$root/patches/j16/voile-lkd-diag.patch"
    git -C "$src" apply "$root/patches/mono/voile-lkd.patch"
else
    "$root/patches/mono/apply.sh" "$src"
fi
if [ -f "$here/voile-lkd-tranches.patch" ]; then
    git -C "$src" apply --check "$here/voile-lkd-tranches.patch"
    git -C "$src" apply "$here/voile-lkd-tranches.patch"
fi
# Côté fexdarwin (Codex), seulement fexdarwin/ : appliqué s'il existe.
if [ -f "$root/slots/fexdarwin/fexdarwin-tranches.patch" ]; then
    git -C "$src" apply "$root/slots/fexdarwin/fexdarwin-tranches.patch"
fi
cp "$root/slots/guest_slots.h" "$root/slots/guest_slots.c" "$src/lkd/src/mm/"
