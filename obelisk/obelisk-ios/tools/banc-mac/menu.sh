#!/bin/sh
# Essai au menu principal (hors ligne) : run-auto.py <nom> 260 + touches ; mesure 200-260 s.
n=$1; shift
cd "$(dirname "$0")"
BANC_TOUCHES="150:24;175:31;185:31" python3 run-auto.py "$n" 260 "$@" > "run-$n.console.log" 2>&1
python3 fps.py "run-$n" | tail -3
