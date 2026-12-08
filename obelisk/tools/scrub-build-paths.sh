#!/usr/bin/env bash
# Remove and check builder paths in a built Madeira.app before it is signed and
# zipped into a published IPA.
#
# 1. Debug dylibs (Madeira.debug.dylib, the extensions' .debug.dylib) keep
#    debug-map symbols (N_OSO/N_SO stabs) that name every object file in
#    DerivedData and every static library's build folder. Nothing on the device
#    reads them (the .o files are not shipped), so `strip -S` drops them;
#    exported and local symbols stay.
# 2. Then every file in the bundle is searched for the builder's home folder,
#    user name and the volume that holds the build tree. Any hit stops the
#    build: fix the flag at its source (-ffile-prefix-map, --remap-path-prefix,
#    a configure path) rather than patching bytes.
#
# Usage: scrub-build-paths.sh <Madeira.app>
# MADEIRA_ALLOW_BUILD_PATHS=1 reports hits without failing (local test builds).
set -euo pipefail
APP="${1:?usage: scrub-build-paths.sh <Madeira.app>}"
[[ -d "$APP" ]] || { echo "ERROR: $APP is not a folder" >&2; exit 1; }
STRIP="$(xcrun -f strip 2>/dev/null || command -v strip)"

while IFS= read -r -d '' lib; do
  "$STRIP" -S "$lib"
  echo "stripped debug map: ${lib#"$APP"/}"
done < <(find "$APP" -type f -name '*.debug.dylib' -print0)

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
patterns=("$HOME/" "/Users/$(id -un)/")
case "$ROOT" in
  /Volumes/*) vol="${ROOT#/Volumes/}"; patterns+=("/Volumes/${vol%%/*}/") ;;
esac

hits=0
for p in "${patterns[@]}"; do
  files="$(grep -rlaF -- "$p" "$APP" || true)"
  [[ -n "$files" ]] || continue
  while IFS= read -r f; do
    n="$(grep -aoF -- "$p" "$f" | wc -l | tr -d ' ')"
    echo "builder path '$p' x$n in ${f#"$APP"/}" >&2
    grep -aoE -- "$(printf '%s' "$p" | sed 's/[][\.*^$/]/\\&/g')[^[:cntrl:]\"]{0,80}" "$f" | sort -u | head -3 | sed 's/^/    /' >&2
    hits=$((hits + 1))
  done <<<"$files"
done

if (( hits )); then
  if [[ "${MADEIRA_ALLOW_BUILD_PATHS:-0}" == 1 ]]; then
    echo "WARNING: $hits file(s) still name builder paths (MADEIRA_ALLOW_BUILD_PATHS=1)" >&2
  else
    echo "ERROR: $hits file(s) still name builder paths; not publishing this build" >&2
    exit 1
  fi
else
  echo "no builder paths in ${APP##*/}"
fi
