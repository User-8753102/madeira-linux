# J1.6 — campagne privée

Ces outils ne modifient ni EAC ni le jeu. Ils exécutent des ELF x86-64 autonomes dans
un moteur construit séparément de l'installation Voile. Ne jamais exécuter la campagne
complète sur un moteur non corrigé : les opérations d'écriture sont réservées au moteur
corrigé. `--baseline` limite la référence aux lectures et contrôles.

## Sources et construction

Révisions exactes et empreintes : `../../patches/j16/manifest.json`.
Les deux patchs sont conservés ici, sans fork public ni modification du sous-module distant.

```sh
git clone --recursive https://github.com/Zagrios/voile-lkd.git /tmp/voile-j16
git -C /tmp/voile-j16 checkout 9a210e623bc38a67904b36a040304d0ae9ff72f2
git -C /tmp/voile-j16 submodule update --init --recursive
```

Construire d'abord la référence sans correctif. Elle reçoit seulement le patch de
diagnostic (`voile-lkd-diag.patch` : petite fenêtre et pages témoins), pour servir de
contrôle négatif à la campagne en petite fenêtre :

```sh
git -C /tmp/voile-j16 apply "$PWD/patches/j16/voile-lkd-diag.patch"   # depuis ce dépôt
cd /tmp/voile-j16
./lkd/build.sh lkd
# Le script hôte exige les archives locales fmt et xxhash, même si Homebrew les fournit.
cmake -G Ninja -S fex -B fexdarwin/build/fexcore \
  -DCMAKE_BUILD_TYPE=Release -DCMAKE_C_COMPILER=/usr/bin/clang \
  -DCMAKE_CXX_COMPILER=/usr/bin/clang++ -DENABLE_LTO=OFF \
  -DENABLE_FEX_ALLOCATOR=OFF -DENABLE_JEMALLOC_GLIBC_ALLOC=OFF \
  -DBUILD_TESTING=OFF -DBUILD_THUNKS=OFF -DBUILD_FEXCONFIG=OFF \
  -DENABLE_CCACHE=OFF -DENABLE_GDB_SYMBOLS=OFF -DENABLE_ASSERTIONS=OFF \
  -DENABLE_OFFLINE_TELEMETRY=OFF -DCMAKE_OSX_DEPLOYMENT_TARGET=15.0 \
  -DCMAKE_DISABLE_FIND_PACKAGE_fmt=TRUE -DCMAKE_DISABLE_FIND_PACKAGE_xxhash=TRUE
./fexdarwin/scripts/build.sh
cp fexdarwin/build/host/fexdarwin-run /tmp/j16-before
```

Depuis ce dépôt privé, remettre l'arbre propre, appliquer les patchs puis reconstruire :

```sh
git -C /tmp/voile-j16 checkout -- fexdarwin
patches/j16/apply.sh /tmp/voile-j16
(cd /tmp/voile-j16 && ./lkd/build.sh lkd && ./fexdarwin/scripts/build.sh)
tools/j16/build-probe.sh /tmp/j16-bin
```

Le compilateur Apple clang produit les objets ELF avec `--target=x86_64-unknown-linux-gnu` ;
`ld.lld` est nécessaire (LLVM). Aucun zig ni téléchargement de binaire de test n'est requis.

## Sondes

Exemple avec une racine Debian x86-64 existante, passée en lecture seule :

```sh
python3 tools/j16/run-probes.py --engine /tmp/j16-before --baseline \
  --supervisor /tmp/voile-j16/fexdarwin/scripts/run-with-timeout.sh \
  --root "$J16_ROOT" --bins /tmp/j16-bin --output /tmp/probes-before.json
python3 tools/j16/run-probes.py \
  --engine /tmp/voile-j16/fexdarwin/build/host/fexdarwin-run \
  --supervisor /tmp/voile-j16/fexdarwin/scripts/run-with-timeout.sh \
  --root "$J16_ROOT" --bins /tmp/j16-bin --output /tmp/probes-after.json
```

Par défaut, le runner réduit la fenêtre invitée à 4 Gio (`FEXDARWIN_GUEST_SIZE`) et place
64 Kio de pages hôte témoins juste après (`FEXDARWIN_WINDOW_CANARY=1`). Le moteur vérifie
ces pages à la sortie et termine avec le code 99 si elles ont changé ; une lecture non
bornée y obtient `ACCESS` au lieu d'une faute. Avec la fenêtre complète (`--window-size full`),
la fin de fenêtre est le plafond de l'espace d'adressage hôte : un débordement y faute
de toute façon et les cas de fin de fenêtre ne prouvent rien. La référence `--baseline`
en petite fenêtre doit lire les pages témoins (`above` et les cas `tail` en lecture
renvoient `ACCESS`) : c'est le contrôle qui montre que la campagne détecte le défaut.

Cas ajoutés après la relecture de J1.6 : FXSAVE/FXRSTOR, XSAVE/XRSTOR, FNSAVE/FRSTOR et
FNSTENV dont la base est dans la fenêtre et les champs suivants au-delà (`tail`), les mêmes
instructions qui tiennent exactement (`fit`, aucune faute attendue), un sélecteur de
segment au-delà de la table des descripteurs (`selector`, `selector_near` par MOV ES,
`selector_iret` par le CS d'IRETQ ; #GP(sélecteur)), et `futex`/`rt_sigaction`
avec un pointeur invalide (`EFAULT`).

Le superviseur est obligatoire : durée bornée, groupe de processus et arrêt des invités
quand leur superviseur disparaît. Chaque cas tourne dans un processus séparé.
La cible partagée est l'adresse locale de `memcpy` dans le cache dyld, obtenue par `dlsym`
via ctypes, et jamais une adresse d'un autre processus privé. Elle change au redémarrage.
Le runner force la base diagnostique de 1 Tio. Il contrôle le signal invité, l'adresse,
le code et le site de faute sur les cas pertinents. Les fautes de chargement d'instruction
ont un RIP égal à la cible ; le saut non canonique faute au site du saut.
La CI privée exécute `native-oracle.py` directement sur un Linux x86-64 et compare les
145 cas communs par `compare-oracle.py` (105 avant la relecture). Un cas absent de la
capture FEX archivée compte comme un échec. Les captures natives et la comparaison sont
archivées dans `docs/phase1/resultats/j16/`. Sur Linux, `J16_LINKER=ld` permet de construire
les ELF avec le linker système ; le Mac utilise `ld.lld`.

## Performance

Exécuter sans campagne de sondes ni compilation simultanée :

```sh
python3 tools/j16/run-bench.py --before /tmp/j16-before \
  --after /tmp/voile-j16/fexdarwin/build/host/fexdarwin-run \
  --supervisor /tmp/voile-j16/fexdarwin/scripts/run-with-timeout.sh \
  --root "$J16_ROOT" --bins /tmp/j16-bin --pairs 9 --output /tmp/bench.json
```

Une paire d'échauffement est exclue, suivie de neuf paires alternées AB/BA. Chronométrage
invité `CLOCK_MONOTONIC` : le démarrage du processus est exclu ; la première compilation
JIT de la boucle peut être incluse. Chaque ELF est identique avant/après et les checksums
sont comparés. Les boucles scalaires font 100 millions d'itérations ; REP copie/remet à
zéro 1 000 blocs de 64 Kio. Une copie représente deux accès mémoire par octet.
Les résultats ne sont pas extrapolables à une partie de Rocket League ou au GPU.
