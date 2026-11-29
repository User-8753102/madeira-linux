#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${1:?output directory}
mkdir -p "$out"
linker=${J16_LINKER:-ld.lld}
clang --target=x86_64-unknown-linux-gnu -c -O2 -ffreestanding -fno-builtin -fno-stack-protector -fno-pie -mno-red-zone "$here/probe.c" -o "$out/probe.o"
"$linker" -static -e _start -Ttext=0x401000 -z max-page-size=16384 "$out/probe.o" -o "$out/probe"
clang --target=x86_64-unknown-linux-gnu -c -O2 -ffreestanding -fno-builtin -fno-stack-protector -fno-pie -mno-red-zone "$here/bench.c" -o "$out/bench.o"
"$linker" -static -e _start -Ttext=0x401000 -z max-page-size=16384 "$out/bench.o" -o "$out/bench"
