#!/usr/bin/env bash
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
out="${1:?Indiquer un répertoire de sortie}"
mkdir -p "$out"
"${CLANG:-clang}" --target=x86_64-linux-gnu -c "$here/hello.S" -o "$out/hello.o"
"${LD_LLD:-ld.lld}" -m elf_x86_64 -z max-page-size=16384 -static -e _start -o "$out/hello" "$out/hello.o"
