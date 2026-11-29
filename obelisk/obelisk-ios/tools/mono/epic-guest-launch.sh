#!/bin/sh
# Exécuté par le sh invité. Le fichier privé du lanceur contient un argument par ligne.
set +x
set -eu
args_file=/home/user/.obelisk-epic-args
[ "$#" -ge 1 ] && [ -f "$args_file" ] || exit 2
while IFS= read -r arg; do
    set -- "$@" "$arg"
done < "$args_file"
rm -- "$args_file"
exec /opt/wine/bin/wine "$@"
