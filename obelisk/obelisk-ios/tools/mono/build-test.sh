#!/bin/sh
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
out=${1:?output directory}
mkdir -p "$out"
clang --target=x86_64-unknown-linux-gnu -c -O1 -ffreestanding -fno-builtin -fno-stack-protector -fno-pie -mno-red-zone "$here/fork-exec.c" -o "$out/fork-exec.o"
ld.lld -static -e _start -Ttext=0x401000 -z max-page-size=16384 "$out/fork-exec.o" -o "$out/fork-exec"
# Valid ELF identification, truncated before the program headers are available.
head -c 64 "$out/fork-exec" > "$out/truncated-elf"
chmod +x "$out/truncated-elf"
clang --target=x86_64-unknown-linux-gnu -c -O1 -ffreestanding -fno-builtin -fno-stack-protector -fno-pie -mno-red-zone "$here/maps-hold.c" -o "$out/maps-hold.o"
ld.lld -static -e _start -Ttext=0x401000 -z max-page-size=16384 "$out/maps-hold.o" -o "$out/maps-hold"
clang --target=x86_64-unknown-linux-gnu -c -O1 -ffreestanding -fno-builtin -fno-stack-protector -fno-pie -mno-red-zone "$here/concurrency.c" -o "$out/concurrency.o"
ld.lld -static -e _start -Ttext=0x401000 -z max-page-size=16384 "$out/concurrency.o" -o "$out/concurrency"
clang --target=x86_64-unknown-linux-gnu -c "$here/slot-boundary.S" -o "$out/slot-boundary.o"
ld.lld -static -e _start -Ttext=0x401000 -z max-page-size=16384 "$out/slot-boundary.o" -o "$out/slot-boundary"
