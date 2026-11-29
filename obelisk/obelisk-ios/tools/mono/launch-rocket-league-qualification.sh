#!/bin/bash
# Host adapter for run-epic-qualification.py. The Obelisk launcher accepts
# ENGINE_FOR_MEASURE in the qualification copy, with --trace-signals enabled.
set +x
set -eu
mode=$1 launcher=$2 supervisor=$3 runtime=$4 install=$5
export ENGINE_FOR_MEASURE=$6
shift 6
[ "$#" -eq 0 ] || exit 2
home=${OBELISK_QUALIF_HOME:?}
[ -f "$home/.obelisk-epic-args" ] && [ -f "$home/.obelisk-epic-launch" ] || exit 2

# Raccorde la copie de qualification au sh invité. Échoue si le lanceur fourni
# a changé de structure. Le code Epic ne passe jamais par ce script hôte.
python3 - "$launcher" "$home/launch-qualification.sh" <<'PYTHON'
from pathlib import Path
import sys

source, target = map(Path, sys.argv[1:])
script = source.read_text()
old_wine = '/opt/wine/bin/wine "$@"; status=$?'
old_game = '/opt/game=$install;'
if script.count(old_wine) != 1 or script.count(old_game) != 1:
    raise SystemExit("Le lanceur de qualification n’a pas la structure attendue.")
target.write_text(
    script.replace(old_wine, '/bin/sh /home/user/.obelisk-epic-launch "$@"; status=$?')
          .replace(old_game, '/opt/game=$install:ro;')
)
PYTHON
launcher="$home/launch-qualification.sh"
case "$mode" in
  off) unset LKD_SLOT_POOL_MB LKD_SLOT_SHIFT ;;
  on) export LKD_SLOT_POOL_MB=32768 LKD_SLOT_SHIFT=26 ;;
  *) exit 2 ;;
esac
export OBELISK_FEX_ARGS="--fex-config MULTIBLOCK=0"
export OBELISK_APP_NAME="Rocket League — qualification $mode"
export DXMT_LOG_LEVEL=debug DXMT_LOG_PATH="${OBELISK_QUALIF_HOME:?}"
exec "$supervisor" "${RL_SECONDS:?}" bash "$launcher" "$runtime" "$OBELISK_QUALIF_HOME" \
  "$install" /opt/game/Binaries/Win64 \
  --env HOME=/home/user --env USER=user --env LOGNAME=user \
  --env PATH=/opt/wine/bin:/usr/bin:/bin --env LANG=en_US.UTF-8 \
  --env WINEPREFIX=/home/user/prefix --env WINEARCH=win64 \
  --env 'WINEDLLOVERRIDES=mscoree,mshtml=;winemenubuilder.exe=d;d3d11,dxgi,d3d12=n' \
  --env VTEST_SOCKET_NAME=/run/obelisk/vtest.sock --env NPT_DEBUG=force_vtest \
  -- /opt/game/Binaries/Win64/RocketLeague_EAC.exe
