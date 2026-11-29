#!/bin/sh
# Essai Free Play hors ligne (Deadeye Canyon) : titre → menu → Training → Free Play → Accept ; mesure après 300 s.
n=$1; shift
cd "$(dirname "$0")"
BANC_TOUCHES="150:24;175:31;185:31;200:c 54 401;212:c 356 433;224:c 325 240;236:c 325 350;248:c 636 467;258:31" python3 run-auto.py "$n" 380 "$@" > "run-$n.console.log" 2>&1
python3 fps.py "run-$n" | tail -4
S=${SNAP_DIR:-/tmp/obelisk-freeplay}
sips -s format png "run-$n/snap.ppm" --out "$S/$n.png" >/dev/null 2>&1
