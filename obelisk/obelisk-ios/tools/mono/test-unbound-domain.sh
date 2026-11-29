#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
src=${1:?source checkout}
build=${2:?build directory}
mode=${3:?ON or OFF}
case "$mode" in
  ON) set -- -DLKD_MONO_PROCESS=1 ;;
  OFF) set -- ;;
  *) exit 2 ;;
esac
/usr/bin/clang++ -std=c++20 -O2 -DNDEBUG -Wall -Wextra -Werror "$@" \
  -I"$src/fexdarwin/include" -I"$src/fex/FEXCore/include" -I"$src/lkd/include" "$here/unbound-domain.cpp" \
  "-Wl,-force_load,$build/lkd/lib/liblkd.a" -o "$build/test-unbound-domain"
"$build/test-unbound-domain"
