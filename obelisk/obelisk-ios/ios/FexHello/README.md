# FexHello · J2.2

Le témoin ELF x86-64 statique `hello.S` écrit `hello FEX\n` sur stdout,
puis quitte avec le statut 0 si le nombre d’octets écrits est correct.
L’inventaire des écritures de code et les résultats sont dans
[l’ADR J2.2](../../docs/adr/phase2-j22-fexcore-iphoneos.md).

## Validation sur macOS arm64

Préparer un checkout dédié. Installer Xcode, CMake, Ninja, Clang et LLD.
Définir `LD_LLD` avec le chemin de `ld.lld` s’il est absent du `PATH`.

```sh
git clone https://github.com/Zagrios/voile-lkd.git /tmp/obelisk-voile
git -C /tmp/obelisk-voile checkout 9a210e623bc38a67904b36a040304d0ae9ff72f2
git -C /tmp/obelisk-voile submodule update --init fex
./ios/FexHello/build-fexhello.sh macos /tmp/obelisk-voile/fex /tmp/fexhello-mac
/tmp/fexhello-mac/hello-mac /tmp/fexhello-mac/hello
```

Le CLI réserve une région RX avec Mach et ouvre l’alias RW avec le même
`CodeArena.c` que l’app. Le script applique le patch FEX de J1.5 et
le patch d’exécution RX/RW avant de compiler les archives.

## Construction et installation sur iPhone

Utiliser XcodeGen et le même checkout FEX. Le script applique aussi les
adaptations iPhoneOS de la PR #9, génère le projet et intègre `hello.elf`
au bundle.

```sh
./ios/FexHello/build-fexhello.sh iphoneos /tmp/obelisk-voile/fex /tmp/fexhello-ios
cd ios/FexHello
xcodebuild -project FexHello.xcodeproj -scheme FexHello \
  -configuration Debug -destination "id=$IPHONE_ID" -derivedDataPath build/device \
  DEVELOPMENT_TEAM="$DEVELOPMENT_TEAM" -allowProvisioningUpdates build
codesign -d --entitlements :- build/device/Build/Products/Debug-iphoneos/FexHello.app
xcrun devicectl device install app --device "$IPHONE_ID" \
  build/device/Build/Products/Debug-iphoneos/FexHello.app
```

Vérifier que la signature de développement donne `get-task-allow`. Ouvrir
l’app depuis l’écran d’accueil, toucher « Attacher StikDebug », puis
« Hello x86-64 ». L’affichage attendu est `hello FEX` suivi du statut 0.
Le bouton « Tester l’arène » appelle séparément le témoin ARM64. Chaque
essai demande une réservation et un détachement à StikDebug. Attacher
StikDebug de nouveau avant de toucher l’autre bouton.
