#!/bin/sh
# Private measurement patch (budget mémoire) on top of patches/mono: OBELISK_JIT_* variables, inactive by default.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source=${1:?path to clean pinned recursive voile-lkd checkout}
"$here/../mono/apply.sh" "$source"
git -C "$source/fex" apply --check "$here/fex-jit-plafond.patch"
git -C "$source/fex" apply "$here/fex-jit-plafond.patch"
