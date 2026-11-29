#!/bin/sh
# Apply only to the pinned, clean source trees. Never pushes to upstream.
set -eu
patches=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
source=${1:?path to voile-lkd checkout}
[ "$(git -C "$source" rev-parse HEAD)" = 9a210e623bc38a67904b36a040304d0ae9ff72f2 ] || { echo 'Unexpected voile-lkd revision' >&2; exit 1; }
[ "$(git -C "$source/fex" rev-parse HEAD)" = fa0eef3cb385763d253d92281f3bb0c2056d96eb ] || { echo 'Unexpected FEX revision' >&2; exit 1; }
git -C "$source" diff HEAD --quiet -- fexdarwin lkd || { echo 'Modified voile-lkd source' >&2; exit 1; }
git -C "$source/fex" diff HEAD --quiet || { echo 'Modified FEX source' >&2; exit 1; }
git -C "$source" apply --check "$patches/voile-lkd.patch"
git -C "$source/fex" apply --check "$patches/fex.patch"
git -C "$source" apply "$patches/voile-lkd.patch"
# Diagnostics only (small window and canary pages for the probe campaign).
git -C "$source" apply "$patches/voile-lkd-diag.patch"
git -C "$source/fex" apply "$patches/fex.patch"
