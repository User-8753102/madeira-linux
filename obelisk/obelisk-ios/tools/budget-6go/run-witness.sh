#!/bin/bash
# Usage: run-witness.sh OUT TAG [ARG]...   One run of jit-migration under the measurement engine.
# Environment: ENGINE (fexdarwin-run built with patches/budget-6go), ROOT (read-only Linux root), BINS (folder holding
# jit-migration), SUPERVISOR (fexdarwin/scripts/run-with-timeout.sh), FEXARGS (extra engine options, for example
# "--fex-config MULTIBLOCK=0"), plus any OBELISK_JIT_* variable, passed through unchanged.
# Writes OUT/TAG/{jit.log,stdout.txt,stderr.txt,rc.txt,times.txt}.
set -u
out=$1/$2; shift 2
mkdir -p "$out"; : > "$out/jit.log"
start=$(python3 -c 'import time;print(time.time())')
# shellcheck disable=SC2086
OBELISK_JIT_LOG=$out/jit.log FEXDARWIN_LKD=1 FEXDARWIN_ROOT="$ROOT" FEXDARWIN_ROOT_RO=1 FEXDARWIN_BIND="/mono=$BINS:ro" \
  FEXDARWIN_GUEST_BASE=0x10000000000 "$SUPERVISOR" 120 "$ENGINE" ${FEXARGS:-} /mono/jit-migration "$@" \
  > "$out/stdout.txt" 2> "$out/stderr.txt"
echo "rc=$?" > "$out/rc.txt"
end=$(python3 -c 'import time;print(time.time())')
echo "$start $end" > "$out/times.txt"
cat "$out/rc.txt" "$out/stdout.txt"
