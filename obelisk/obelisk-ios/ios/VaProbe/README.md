# VaProbe · espace d'adressage iOS (ADR-0009)

Mesure ce qu'une app iOS peut réserver comme adresses, et où. Pas de JIT, pas de
StikDebug : la sonde ne fait que des réservations sans accès (`PROT_NONE`), toutes
libérées, sans toucher de page.

Trois cibles, même code, entitlements différents :

| Cible | Bundle id | Entitlements en plus de `get-task-allow` |
| --- | --- | --- |
| `VaProbe` (« VA base ») | `com.obelisk.vaprobe` | aucun |
| `VaProbeEVA` (« VA EVA ») | `com.obelisk.vaprobe.eva` | `com.apple.developer.kernel.extended-virtual-addressing` |
| `VaProbeIML` (« VA IML ») | `com.obelisk.vaprobe.iml` | `com.apple.developer.kernel.increased-memory-limit` |

Si la signature refuse un entitlement pour ce compte, noter l'erreur exacte : c'est un
résultat.

## Contrôle sur macOS

```sh
ios/VaProbe/build-mac.sh /tmp/vaprobe && /tmp/vaprobe/vaprobe-mac
```

Attendu sur macOS arm64 : une réservation d'un seul tenant d'environ 127 Tio, comme celle
de fexdarwin. Le CI (`.github/workflows/ios-vaprobe.yml`) lance ce contrôle et compile les
trois cibles pour iphoneos.

## iPhone

```sh
cd ios/VaProbe && xcodegen generate
for s in VaProbe VaProbeEVA VaProbeIML; do
  xcodebuild -project VaProbe.xcodeproj -scheme "$s" -configuration Debug \
    -destination "id=$IPHONE_ID" -derivedDataPath build/device \
    DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" -allowProvisioningUpdates build
  codesign -d --entitlements :- "build/device/Build/Products/Debug-iphoneos/$s.app"
  xcrun devicectl device install app --device "$IPHONE_ID" \
    "build/device/Build/Products/Debug-iphoneos/$s.app"
done
```

Lancer chaque app depuis l'écran d'accueil (pas sous Xcode), toucher « Mesurer », puis
« Copier ». Archiver les trois rapports bruts avec la sortie de `codesign` dans
`docs/phase2/resultats/j23/`.
