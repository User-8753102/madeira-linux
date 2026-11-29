#!/usr/bin/env bash
# Applique à un checkout FEX fa0eef3 propre : patch J1.6 (patches/j16/fex.patch), puis le mode
# table de tranches (ADR-0009). Patch privé, usage éducatif, non proposé à FEX.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
fex="${1:?Indiquer un checkout FEX dédié}"
rev=fa0eef3cb385763d253d92281f3bb0c2056d96eb
[[ "$(git -C "$fex" rev-parse HEAD)" == "$rev" ]] || { echo "Révision FEX attendue : $rev" >&2; exit 1; }
for patch in "$here/../../patches/j16/fex.patch" "$here/fex-tranches.patch"; do
    if ! git -C "$fex" apply --reverse --check "$patch" 2>/dev/null; then
        git -C "$fex" apply "$patch"
    fi
done
# La copie de GuestSlots.h dans le patch doit être celle testée par slots/tests.
cmp -s "$here/GuestSlots.h" "$fex/FEXCore/Source/Interface/Core/JIT/GuestSlots.h" || { echo "GuestSlots.h diffère du patch" >&2; exit 1; }
