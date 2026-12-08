#!/usr/bin/env bash
# Remove and check builder paths in a built Madeira.app before it is signed and
# zipped into a published IPA.
#
# 1. Binaries built here (Madeira.debug.dylib, the extensions' executables and
#    .debug.dylib) keep debug-map symbols (N_OSO/N_SO stabs) that name every
#    object file in DerivedData and every static library's build folder. Nothing
#    on the device reads them (the .o files are not shipped), so `strip -S`
#    drops them; exported and local symbols stay. Only binaries whose stabs name
#    a builder path are stripped: prebuilt ones (ObeliskCore, DXMTNative, the
#    Metal IR converter) are left as they are.
# 2. Then every file in the bundle is searched for the builder's home folder,
#    user name and the volume that holds the build tree. Any hit stops the
#    build: fix the flag at its source (-ffile-prefix-map, --remap-path-prefix,
#    a configure path) rather than patching bytes.
#
# Usage: scrub-build-paths.sh <Madeira.app>
# MADEIRA_ALLOW_BUILD_PATHS=1 reports hits without failing (local test builds);
# so does GitHub Actions, whose paths name the runner, not a person.
#
# Swift's escaping-closure checks (Debug builds) embed each source file's real
# absolute path and ignore -file-prefix-map. A local release build therefore
# runs from a copy of the tree at a neutral path (e.g. /private/tmp/madeira-src;
# Xcode resolves a symlinked project, so a link is not enough).
set -euo pipefail
APP="${1:?usage: scrub-build-paths.sh <Madeira.app>}"
[[ -d "$APP" ]] || { echo "ERROR: $APP is not a folder" >&2; exit 1; }
STRIP="$(xcrun -f strip 2>/dev/null || command -v strip)"

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
patterns=("$HOME/" "/Users/$(id -un)/")
case "$ROOT" in
  /Volumes/*) vol="${ROOT#/Volumes/}"; patterns+=("/Volumes/${vol%%/*}/") ;;
esac

NM="$(xcrun -f nm 2>/dev/null || command -v nm)"
while IFS= read -r -d '' bin; do
  file -b "$bin" | grep -q 'Mach-O' || continue
  stabs="$("$NM" -ap "$bin" 2>/dev/null | grep ' OSO ' || true)"
  [[ -n "$stabs" ]] || continue
  for p in "${patterns[@]}"; do
    if grep -qF -- "$p" <<<"$stabs"; then
      "$STRIP" -S "$bin"
      echo "stripped debug map: ${bin#"$APP"/}"
      break
    fi
  done
done < <(find "$APP" -type f \( -name '*.dylib' -o -perm -u+x \) -print0)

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
  if [[ "${MADEIRA_ALLOW_BUILD_PATHS:-0}" == 1 || "${GITHUB_ACTIONS:-}" == true ]]; then
    echo "WARNING: $hits file(s) still name builder paths (MADEIRA_ALLOW_BUILD_PATHS=1)" >&2
  else
    echo "ERROR: $hits file(s) still name builder paths; not publishing this build" >&2
    exit 1
  fi
else
  echo "no builder paths in ${APP##*/}"
fi
