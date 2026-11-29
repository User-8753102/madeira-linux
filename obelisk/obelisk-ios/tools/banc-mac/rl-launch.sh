#!/bin/sh
# Lanceur invité de Rocket League dans ObeliskHello (lot 5). Lancé par l'app sous fexdarwin.
# Le fichier privé des arguments Epic (un par ligne, 0600, créé en exclusif par l'app) est lu
# puis supprimé avant Wine, comme sur le banc Mac (ADR-0020). Rien n'est affiché de son contenu.
# L'app crée /home/user/.obelisk-stop pour arrêter le jeu (fin du Free Play ou bouton).
# OBELISK_RL_EXE remplace l'exécutable : banc Mac seulement, pour vérifier ce lanceur sans le jeu.
set +x
set -u
args_file=/home/user/.obelisk-epic-args
stop_file=/home/user/.obelisk-stop
exe=${OBELISK_RL_EXE:-/opt/game/Binaries/Win64/RocketLeague_EAC.exe}
[ -f "$args_file" ] || { echo "[rl] arguments absents" >&2; exit 2; }
set --
while IFS= read -r arg; do
    set -- "$@" "$arg"
done < "$args_file"
rm -f -- "$args_file"
[ ! -e "$args_file" ] || { echo "[rl] arguments non supprimés" >&2; exit 2; }
echo "[rl] arguments lus et supprimés ($# lignes)" >&2

export USER=user LOGNAME=user LANG=en_US.UTF-8 WINEARCH=win64 WINEPREFIX=/home/user/prefix
export WINEDLLOVERRIDES='mscoree,mshtml=;winemenubuilder.exe=d;d3d11,dxgi,d3d12=n'
export VTEST_SOCKET_NAME=/run/obelisk/vtest.sock NPT_DEBUG=force_vtest
export TZ=${TZ:-CET-1CEST,M3.5.0,M10.5.0/3}
case $exe in /opt/game/*) cd /opt/game/Binaries/Win64 ;; esac

/opt/wine/bin/wineserver -p0
echo "[rl] étape=wineserver statut=$?" >&2
/opt/wine/bin/wine "$exe" "$@" &
game=$!
set --
echo "[rl] étape=jeu" >&2
# RocketLeague_EAC.exe lance le jeu puis se termine. Sous LKD, wineserver -w rend la main tout de suite
# (banc Mac et iPhone, 8 novembre) : après le lanceur EAC, on n'attend plus que la demande d'arrêt de l'app.
status=
while :; do
    if [ -z "$status" ] && ! kill -0 "$game" 2>/dev/null; then
        wait "$game"
        status=$?
        echo "[rl] lanceur EAC terminé, statut $status ; le jeu continue" >&2
    fi
    if [ -e "$stop_file" ]; then
        # wineserver -k peut ne pas rendre la main (banc Mac) : l'app ferme le processus après 20 s.
        echo "[rl] arrêt : wineserver -k" >&2
        /opt/wine/bin/wineserver -k
        break
    fi
    # Un seul sleep toutes les 15 s : chaque sleep est un processus invité (domaine LKD + contexte FEX). À 1 s,
    # ~57 processus/min ont fait monter les régions VM pendant tout l'essai de 11h28. L'app ferme de toute façon
    # le processus 20 s après une demande d'arrêt.
    sleep 15
done
echo "[rl] fin du lanceur" >&2
exit "${status:-0}"
