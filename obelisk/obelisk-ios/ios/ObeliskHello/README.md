# ObeliskHello · J3.1

App iOS de test : LKD (mono, tranches 32 Gio / 64 Mio, fichier swap) et fexdarwin + FEXCore
dans un seul processus. Elle exécute un ELF Linux x86-64 via LKD. Voir
[ADR-0017](../../docs/adr/0017-app-obeliskhello-j31.md).

## Construire

```sh
git clone https://github.com/Zagrios/voile-lkd.git /chemin/voile
git -C /chemin/voile checkout 9a210e623bc38a67904b36a040304d0ae9ff72f2
git -C /chemin/voile submodule update --init fex
git -C /chemin/voile/fex submodule update --init External/{fmt,range-v3,unordered_dense,xxhash,tracy,rpmalloc}
ios/ObeliskHello/build-obelisk-hello.sh /chemin/voile /chemin/build
cd ios/ObeliskHello
xcodebuild -project ObeliskHello.xcodeproj -scheme ObeliskHello -configuration Debug \
  -destination 'generic/platform=iOS' -derivedDataPath build/device -allowProvisioningUpdates build
xcrun devicectl device install app --device "$IPHONE_ID" build/device/Build/Products/Debug-iphoneos/ObeliskHello.app
```

Il faut Xcode, CMake, Ninja, XcodeGen et `ld.lld`, plus le rootfs Linux d'Obelisk (troisième
argument facultatif du script). Signature : équipe `<TEAM_ID>`, avec `get-task-allow`, IML,
EVA et `increased-debugging-memory-limit`.

## Utiliser

1. Ouvrir l'app depuis l'écran d'accueil, jamais depuis Xcode.
2. Toucher « Attacher StikDebug ». StikDebug s'ouvre, puis l'app revient.
3. Choisir le swap (8192 Mio ou aucun), puis « Tout lancer » : les six essais s'enchaînent dans
   un seul lancement de LKD. Les boutons individuels rejouent un essai seul.
4. Un lancement de LKD par lancement de l'app : pour recommencer, fermer l'app depuis le
   sélecteur d'apps. `logs/essai-en-cours.txt` (avec fsync) nomme l'essai pendant lequel l'app
   s'est fermée, et l'app l'affiche au lancement suivant.

Les journaux sont dans Fichiers > Sur mon iPhone > ObeliskHello > logs : un journal complet,
plus un fichier par essai pour « Tout lancer ». Par câble :
`xcrun devicectl device copy from --device ID --domain-type appDataContainer --domain-identifier com.obelisk.hello --source Documents/logs --destination DOSSIER`.

## Banc macOS

`mac/hello-mac.cpp` lie le même `Engine.cpp` aux bibliothèques construites pour macOS, avec la même
arène RX + alias RW. Il sert à reproduire un essai sans l'iPhone.
Chacun se termine par le statut, le pic de `phys_footprint`, l'arène utilisée, le pic de
threads hôtes et la taille de leurs piles.

Le banc rendu lie `GamepadInput.m` et le framework GameController. Son
répertoire `OBH_WSD`, privé (0700), accueille aussi `input.sock`.

Pour qualifier le coût du plafond adaptatif sur Mac, lancer le banc avec
`OBH_MAC_ARENA_MB=8192 OBH_MAC_UNCAPPED=1`. Le banc recycle ses générations
dans l’arène large. `OBH_NO_ARENA=1` sélectionne le témoin MAP_JIT.
Voir l’[ADR-0024](../../docs/adr/0024-qualifier-le-cache-jit-sur-le-banc-mac.md).


## Variante de rendu D3D11

Après le build de base, préparer des checkouts de Neptune et de DXMT Zagrios
aux révisions indiquées dans `render/build-render.sh`. Le script demande aussi
la source LLVM (dossier `llvm`) et son build LLVM 15 arm64 iOS. Installer Meson,
Ninja, Mako, PyYAML et le compilateur MinGW x86-64.

```sh
ios/ObeliskHello/render/build-render.sh "$NEPTUNE_SRC" "$DXMT_SRC" "$LLVM_IOS_BUILD" "$LLVM_SRC" "$RENDER_BUILD"
```

Le script prépare une copie des sources dans `$RENDER_BUILD`, construit les
dépendances, place les DLL Neptune à côté du témoin et génère le projet signé
via `app-render.yml`. Si le runtime Voile est ailleurs, indiquer son dossier
`linux/windows` via `OBH_VOILE_WINDOWS`. Compiler ce projet
avec Xcodebuild comme pour le build de base. Le bouton « Triangle D3D11 animé
(60 s) » est disponible dans cette variante.
