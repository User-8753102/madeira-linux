#!/bin/sh
# Private measurement patch (budget 6 Go) on top of patches/budget-memoire: OBELISK_JIT_MIGRATE, inactive by default.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source=${1:?path to clean pinned recursive voile-lkd checkout}
"$here/../budget-memoire/apply.sh" "$source"
git -C "$source/fex" apply --check "$here/fex-jit-migration.patch"
git -C "$source/fex" apply "$here/fex-jit-migration.patch"
