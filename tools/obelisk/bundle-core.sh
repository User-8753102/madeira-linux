#!/usr/bin/env bash
# Opt-in only. A normal Madeira build needs no Obelisk sources or guest assets.
set -euo pipefail
app="${CODESIGNING_FOLDER_PATH:?Xcode app output required}"
framework="${MADEIRA_OBELISK_CORE_FRAMEWORK:-}"
guest="${MADEIRA_OBELISK_GUESTFILES:-}"
if [[ -z "$framework" && -z "$guest" ]]; then
    rm -rf "$app/Frameworks/ObeliskCore.framework" "$app/obelisk-guestfiles"
    exit 0
fi
[[ -s "$framework/ObeliskCore" && -f "$framework/Info.plist" ]] || {
    echo "error: MADEIRA_OBELISK_CORE_FRAMEWORK must name the built iOS framework"; exit 1;
}
[[ -s "$guest/runtime-id.txt" && -f "$guest/wine/bin/wine" ]] || {
    echo "error: Stage the Linux guest files and set MADEIRA_OBELISK_GUESTFILES"; exit 1;
}
mkdir -p "$app/Frameworks"
rm -rf "$app/Frameworks/ObeliskCore.framework" "$app/obelisk-guestfiles"
ditto "$framework" "$app/Frameworks/ObeliskCore.framework"
ditto "$guest" "$app/obelisk-guestfiles"
if [[ -n "${EXPANDED_CODE_SIGN_IDENTITY:-}" && "${CODE_SIGNING_ALLOWED:-}" != NO ]]; then
    codesign --force --sign "$EXPANDED_CODE_SIGN_IDENTITY" --timestamp=none "$app/Frameworks/ObeliskCore.framework"
fi
