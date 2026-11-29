#!/usr/bin/env bash
# Tests de la table de tranches. Sur l'hôte (Linux ou macOS), puis en arm64 :
# natif si l'hôte est arm64 (macOS ou Linux), sinon sous qemu-aarch64-static si présent.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
out="${1:-$(mktemp -d)}"
mkdir -p "$out"
cc="${CC:-cc}"
src=("$here/guest_slots.c")
"$cc" -O2 -Wall -Wextra -Werror -I"$here" "${src[@]}" "$here/tests/test_slots.c" -o "$out/test_slots" -lpthread
"$cc" -O2 -Wall -Wextra -Werror -I"$here" "${src[@]}" "$here/tests/stress_slots.c" -o "$out/stress_slots" -lpthread
# Tailles de tranche : bornes et défaut (GS_TEST_SHIFTS pour en tester d'autres).
for shift in ${GS_TEST_SHIFTS:-21 24 26 30}; do
    GS_TEST_SHIFT=$shift "$out/test_slots"
    GS_TEST_SHIFT=$shift "$out/stress_slots" "${GS_STRESS_ROUNDS:-200000}" 600
    GS_TEST_SHIFT=$shift "$out/stress_slots" 50000 40 # réserve presque pleine : ENOMEM
done
native_arm64=0
[[ "$(uname -s)" == Linux && "$(uname -m)" == aarch64 ]] && native_arm64=1
[[ "$(uname -s)" == Darwin && "$(uname -m)" == arm64 ]] && native_arm64=1
if (( native_arm64 )); then
    "$cc" -O1 -Wall -Wextra -Werror -I"$here" "${src[@]}" "$here/tests/test_xlate_arm64.c" -o "$out/test_xlate" -lpthread
    "$out/test_xlate"
elif command -v aarch64-linux-gnu-gcc >/dev/null && command -v qemu-aarch64-static >/dev/null; then
    aarch64-linux-gnu-gcc -static -O1 -Wall -Wextra -Werror -I"$here" "${src[@]}" "$here/tests/test_xlate_arm64.c" -o "$out/test_xlate" -lpthread
    qemu-aarch64-static "$out/test_xlate"
else
    echo "séquence JIT arm64 non testée ici (ni arm64 Linux, ni qemu-aarch64-static)"
fi
# Code émis par l'émetteur de FEX : FEX_SRC = checkout FEX fa0eef3 (sous-module External/fmt initialisé).
if [[ -n "${FEX_SRC:-}" ]]; then
    inc=(-I"$FEX_SRC/CodeEmitter" -I"$FEX_SRC/FEXCore/include" -I"$FEX_SRC/FEXHeaderUtils" -I"$FEX_SRC/External/fmt/include")
    if (( native_arm64 )); then
        "$cc" -O1 -c -I"$here" "$here/guest_slots.c" -o "$out/gs.o"
        "${CXX:-c++}" -std=c++20 -O1 -DNDEBUG -DFMT_HEADER_ONLY "${inc[@]}" "$here/tests/test_emit_arm64.cpp" "$out/gs.o" -o "$out/test_emit" -lpthread
        "$out/test_emit"
    elif command -v aarch64-linux-gnu-g++ >/dev/null && command -v qemu-aarch64-static >/dev/null; then
        aarch64-linux-gnu-gcc -O1 -c -I"$here" "$here/guest_slots.c" -o "$out/gs.o"
        aarch64-linux-gnu-g++ -std=c++20 -O1 -static -DNDEBUG -DFMT_HEADER_ONLY "${inc[@]}" "$here/tests/test_emit_arm64.cpp" "$out/gs.o" -o "$out/test_emit" -lpthread
        qemu-aarch64-static "$out/test_emit"
    else
        echo "émetteur FEX non testé ici (arm64 Linux ou qemu-aarch64 requis)"
    fi
fi
