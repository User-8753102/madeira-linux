#!/bin/sh
# Private prototype on top of J1.6; no publication or installed-engine mutation.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source=${1:?path to clean pinned recursive voile-lkd checkout}
"$here/../j16/apply.sh" "$source"
"$here/../../slots/fex/apply.sh" "$source/fex"
git -C "$source" apply --check "$here/voile-lkd.patch"
git -C "$source/fex" apply --check "$here/fex.patch"
git -C "$source/fex" apply --check "$here/fex-garde-domaine.patch"
git -C "$source" apply "$here/voile-lkd.patch"
git -C "$source/fex" apply "$here/fex.patch"
git -C "$source/fex" apply "$here/fex-garde-domaine.patch"
