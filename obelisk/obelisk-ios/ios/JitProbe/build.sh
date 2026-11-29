#!/bin/bash
# Génère le projet Xcode depuis project.yml et compile l'app pour le simulateur (non signée).
# Pour une build sur appareil (avec JIT), ouvre JitProbe.xcodeproj dans Xcode, connecte ton
# compte Apple (Settings > Accounts) et lance sur ton iPhone. Voir README.md.
set -euo pipefail
cd "$(dirname "$0")"
command -v xcodegen >/dev/null || { echo "xcodegen manquant : brew install xcodegen" >&2; exit 1; }
xcodegen generate
xcodebuild -project JitProbe.xcodeproj -scheme JitProbe \
  -sdk iphonesimulator -configuration Release \
  -destination 'generic/platform=iOS Simulator' \
  CODE_SIGNING_ALLOWED=NO build
