# Prototype mono-processus (macOS arm64)

Expérimental, moteur seul : ni Wine complet ni iOS qualifiés. Aucun moteur installé n'est remplacé.
Les patchs sont privés, incrémentaux après J1.6 ; ne pas les envoyer à l'amont.

## Reproduction

Prérequis : macOS arm64, Xcode CLI, CMake, Ninja, Python 3, clang et ld.lld capables de produire un ELF Linux x86-64. Racine Linux existante en lecture seule.

```sh
# Depuis ce dépôt ; SOURCE est un clone récursif propre aux révisions du manifeste.
patches/mono/apply.sh "$SOURCE"
tools/mono/build-engine.sh "$SOURCE" /tmp/mono-rebuild ON OFF
tools/mono/build-test.sh /tmp/mono-bin
python3 tools/mono/run-tests.py --engine /tmp/mono-rebuild/host/fexdarwin-run \
  --source "$SOURCE" --root "$ROOT" --bins /tmp/mono-bin --output /tmp/mono-tests
python3 tools/mono/run-maps.py --engine /tmp/mono-rebuild/host/fexdarwin-run \
  --source "$SOURCE" --root "$ROOT" --bins /tmp/mono-bin --size 0x400000000 --output /tmp/mono-maps
# Construire aussi les sondes héritées (voir tools/j16/README.md).
python3 tools/j16/run-probes.py --engine /tmp/mono-rebuild/host/fexdarwin-run \
  --supervisor "$SOURCE/fexdarwin/scripts/run-with-timeout.sh" --root "$ROOT" \
  --bins /tmp/j16-bin --window-size 0x400000000 --output /tmp/j16-mono.json
```

`LKD_MONO_PROCESS=OFF` conserve le backend historique ; utiliser un autre dossier de build et choisir `--window-size full` pour la fenêtre historique. Les trois étages doivent avoir la même option (ABI TLS contrôlée par CMake). L'option est OFF par défaut. `FEXDARWIN_LKD=1` est requis en mode mono. Fenêtre mono par défaut : 16 Gio ; `FEXDARWIN_MONO_WINDOW_SIZE` ajuste la taille, minimum 128 Mio. Le test d'attaque suppose la taille par défaut et la fenêtre enfant adjacente : il vérifie explicitement le placement.

### Qualification Rocket League avec Epic

Utiliser le reçu `.obelisk-install.json` de l’installation et un préfixe
de référence. Le lanceur Python clone le préfixe dans un dossier privé,
demande le nom Epic et un code d’échange frais sans écho, puis écrit les
arguments dans un fichier privé 0600, créé exclusivement dans ce dossier.
Le sh invité lit le fichier et le supprime avant de lancer Wine. Le code
n’entre ni dans l’argv ni dans l’environnement des processus hôtes.
Rocket League reçoit `-ABSLOG` vers un tube nommé du dossier privé. Le
dossier de journaux par défaut est en lecture seule dans le préfixe temporaire.
Le lanceur filtre le flux en mémoire et conserve les marqueurs de progression
et les codes de sortie. Le préfixe temporaire est supprimé en fin d’essai.

Si le compte Epic a été connecté dans Legendary sur le Mac, passer
`--legendary-python` avec le Python de l’environnement Legendary au
lanceur. Celui-ci vérifie que la session Epic correspond au compte du reçu,
puis demande un code d’échange frais pour chaque lancement. L’installation
reste gérée par Obelisk et le lanceur de qualification la monte en lecture seule.

Le lanceur hôte est une copie de `launch.sh` d’Obelisk. Dans la copie de
qualification, l’invocation de `$runtime/engine/fexdarwin-run` utilise
`$ENGINE_FOR_MEASURE` et active `--trace-signals`. Le superviseur provient
du checkout Voile. La copie doit contenir le passage
`/opt/wine/bin/wine "$@"; status=$?` dans son sh invité. L’adaptateur s’en sert
pour lancer le sh qui consomme le fichier. Lancer OFF, puis remplacer `off` et `$ENGINE_OFF` par
`on` et le moteur mono. Saisir un nouveau code pour le second lancement.

```sh
python3 tools/mono/run-epic-qualification.py --receipt "$INSTALL/.obelisk-install.json" \
  --prefix "$PREFIX" --output /tmp/rocket-league-off.json -- \
  bash tools/mono/launch-rocket-league-qualification.sh off "$OBELISK_LAUNCHER" \
  "$SOURCE/fexdarwin/scripts/run-with-timeout.sh" "$RUNTIME" "$INSTALL" "$ENGINE_OFF"
```

### Franchissement d’une tranche

`slot-boundary` intercale une troisième tranche hôte entre deux tranches
invitées voisines. Il vérifie les adresses avec déplacement et index, les accès
de 8 et 16 octets, et les REP STOS/MOVS dans les deux sens. Un argument active
une écriture dont la deuxième page est en lecture seule.

```sh
export FEXDARWIN_LKD=1 FEXDARWIN_ROOT="$ROOT" FEXDARWIN_ROOT_RO=1
export FEXDARWIN_BIND="/mono=/tmp/mono-bin:ro"
ENGINE=/tmp/mono-rebuild/host/fexdarwin-run
LKD_SLOT_POOL_MB=32768 LKD_SLOT_SHIFT=26 "$ENGINE" --trace-signals /mono/slot-boundary
env -u LKD_SLOT_POOL_MB -u LKD_SLOT_SHIFT "$ENGINE" --trace-signals /mono/slot-boundary
# Ajouter « protected » après le chemin invité. Sortie 139 attendue dans les deux modes.
```

### Fork et exec

Les dix scénarios vérifient le fork privé suivi d’exec, le partage de mémoire entre
PID invités avec CLONE_VM, le détachement à exec, vfork et CLONE_VM | CLONE_VFORK,
la reprise après échec d’exec (fichier absent et ELF tronqué), l’isolation des fenêtres,
le refus d’une combinaison de flags non servie, la sortie du parent avant l’enfant et
un échec d’admission (EAGAIN via `FEXDARWIN_MONO_TEST_FAIL_SPAWN`).
Le runner contrôle les PID invités et hôtes dans les traces.

Les threads CLONE_THREAD/CLONE_VM partagent leur contexte et fenêtre. Les tests couvrent
TLS (y compris base zéro), clear_child_tid et exit_group.
MAP_SHARED anonyme/fichier conserve ses alias au fork ; les mappings privés restent COW. Les règles 4/16 Kio du backend existant demeurent.

Le récupérateur joint les workers sortis, détruit leurs caches/piles, puis arrête et joint les helpers du dernier worker d'un domaine, libère son mm/fenêtre/bitmap et détruit son contexte. La réservation Mach est vérifiée lors de sa libération ; la sortie normale vérifie `live_windows=0`. La limite est maintenant **16 domaines simultanément retenus**, réutilisables, et 64 Mio de VMA au fork. DONTFORK/WIPEONFORK restent refusés (ENOMEM via clone). Le test d'échec d'admission couvre aussi le nettoyage avant démarrage du worker.

```sh
python3 tools/mono/run-concurrency.py --engine /tmp/mono-rebuild/host/fexdarwin-run \
  --source "$SOURCE" --root "$ROOT" --bins /tmp/mono-bin --output /tmp/mono-concurrency
python3 tools/mono/validate-patches.py --source "$SOURCE" --output /tmp/mono-patches.json
```

Neuf scénarios supplémentaires : 40 threads successifs et TLS zéro, deux threads concurrents (20 000 incréments atomiques), exit_group d'un enfant multithread laissant le parent vivant, partage anonyme, partage fichier, SMC sur code partagé, 40 forks successifs avec recyclage, 40 échecs d’admission successifs après clonage avec récupération, signaux SIGTERM entre domaines pendant 12 cycles de création/destruction. Le fichier temporaire du test partagé est isolé dans un répertoire créé par le runner puis supprimé. Les preuves v2 sont distinctes des premières captures.

Avec la couche LKD des tranches à `2f6d012` ou plus récente, ajouter
`--remote-code` pour tester une écriture `process_vm_writev` dans le code privé
déjà traduit de l’enfant. Le témoin vérifie le nouveau résultat chez l’enfant,
l’ancien chez le parent et l’identifiant du domaine invalidé dans la trace moteur.

Cette branche repose sur `main` à `f558047`. Le manifeste épingle les sources et
les patchs à utiliser. Le détachement est décrit dans l’[ADR](../../docs/adr/0010-detacher-mm-a-exec-en-mono.md).

Le test de régression de la garde de domaine utilise les archives LKD
de chaque build. Il vérifie le refus d’une adresse hôte sur un nouveau
thread en ON, accepte une table avec une taille nulle et vérifie la
traduction identité en OFF.

```sh
tools/mono/test-unbound-domain.sh "$SOURCE" /tmp/mono-rebuild ON
tools/mono/test-unbound-domain.sh "$SOURCE" /tmp/mono-off OFF
```

## Relevé Wine / outil Rocket League

Construire un backend **OFF ON** (mono désactivé, audit activé). `LKD_PROCESS_AUDIT` écrit les forks hôtes et les exec invités dans stderr, sans arguments ni environnement ; le premier nom `.exe` est réduit à son basename. Les PID hôtes restent natifs.

```sh
tools/mono/build-engine.sh "$SOURCE" /tmp/audit-rebuild OFF ON
# Observer seulement un lancement déjà autorisé, à partir de son superviseur connu :
python3 tools/mono/capture-processes.py --root-pid "$PID" --seconds 25 \
  --audit-log /chemin/vers/stderr-audit.txt --output /tmp/rocket-processes
# Ou superviser une commande explicitement choisie par l'opérateur :
python3 tools/mono/capture-processes.py --seconds 25 --max-engines 24 \
  --output /tmp/wine-processes -- /chemin/vers/superviseur arguments
```

L'outil ne choisit ni ne lance Rocket League de lui-même. Aucun scénario protégé n'est fourni. En observation seule il ne termine aucun processus. En supervision il termine sa propre commande à l'échéance ; utiliser le superviseur voile avec sa limite de temps pour nettoyer les descendants. `ps` ne collecte que PID/PPID/comm. Les lignes d'audit rattrapent les forks très courts et les réapparantements ; sans audit les comptes sont des bornes inférieures. Le pic concurrent reste échantillonné et peut manquer des processus courts. Les forks cumulés et les exec ne sont pas un nombre de processus simultanés.

`inventory.py --help` : catalogue statique des révisions amont épinglées, pas des lignes ajoutées par le prototype. Le résultat inclut aussi déclarations, tests et outils exclus du runtime Darwin. Les dépendances externes et les commandes implicites de tous les scripts de build sont hors périmètre ; interprétation dans le rapport.

Le scénario `admission` vérifie deux refus distincts avant les 40 échecs injectés.
`CLONE_FS | SIGCHLD` sans `CLONE_VM` échoue à la validation avec `EINVAL`.
`CLONE_SYSVSEM | SIGCHLD` passe la validation et le clone privé mono renvoie
`ENOSYS`. La couche LKD des tranches accepte les drapeaux child-TID du fork de glibc.

Sur la branche `phase2/mono-tranches-main`, le script applique aussi la
couche FEX de #10 avant le patch mono. Le témoin ON vérifie la configuration
TLS avec deux tables synthétiques. Pour exécuter en plus le banc natif de #10 :

```sh
FEX_SRC="$SOURCE/fex" GS_TEST_SHIFTS='25 26 27 28 29 30' slots/run-tests.sh /tmp/mono-slots
```
