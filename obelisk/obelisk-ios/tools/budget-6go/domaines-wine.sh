#!/bin/sh
# À exécuter dans le même espace invité que Wine. Le dossier de sortie doit exister.
# Seuls les noms retenus, les identifiants numériques, les intervalles et les droits sortent.
set -eu
out=${1:?dossier privé de sortie}
umask 077
for dir in /proc/[0-9]*; do
    IFS= read -r name < "$dir/comm" 2>/dev/null || continue
    case "$name" in
        wineserver|services.exe|winedevice.exe|plugplay.exe|svchost.exe|explorer.exe|rpcss.exe|RocketLeague.ex|RocketLeague.exe) ;;
        *) continue ;;
    esac
    pid=${dir##*/}
    parent=0
    if [ -r "$dir/status" ]; then
        while read -r key value rest; do
            if [ "$key" = PPid: ]; then
                parent=$value
                break
            fi
        done < "$dir/status"
    fi
    case "$parent" in ''|*[!0-9]*) parent=0 ;; esac
    if [ -r "$dir/maps" ]; then
        printf '%s\t%s\t%s\n' "$pid" "$parent" "$name"
        while read -r interval permissions rest; do
            case "$interval" in *[!0-9a-f-]*|''|-*) continue ;; esac
            case "$permissions" in [r-][w-][x-][ps]) ;; *) continue ;; esac
            printf '%s %s\n' "$interval" "$permissions"
        done < "$dir/maps" > "$out/$pid.maps"
    fi
done > "$out/domaines.tsv"
