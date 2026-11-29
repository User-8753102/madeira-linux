#!/bin/sh
# usage: check-failures.sh <ON|OFF> <sortie de run_tests.sh>
# Échoue si un test échoue sans figurer dans runner-known-failures.txt pour ce mode. Ces échecs
# connus existent sans le patch des tranches sur les runners macos-15 (3 vCPU, délais serrés) :
# même liste sur la base j16 + mono seule (run 42194177528). En mono (ON), la suite générique de
# voile-lkd n'est pas encore prévue pour ce mode (fenêtre identité inactive : EFAULT) : seuls
# test_core_contract, test_core_xlate, test_mm_vma et test_mm_slots passent, les autres sont listés.
set -eu
here=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
mode=$1 out=$2
grep -q '^TOTAL:' "$out" || { echo "run_tests.sh n'a pas terminé" >&2; exit 1; }
bad=0
for t in $(sed -n 's/^FAIL \(test_[a-z0-9_]*\) (exit.*/\1/p' "$out"); do
    if grep -qx "$mode $t" "$here/runner-known-failures.txt"; then
        echo "connu : $t"
    else
        echo "NOUVEL ÉCHEC : $t" >&2
        bad=1
    fi
done
exit $bad
