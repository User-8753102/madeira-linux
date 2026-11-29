# Qualification FexDarwin sur macOS

Mac Apple M5 Pro, macOS 27.2, arm64, 6 novembre 2026. Base Obelisk `871da33`, couche LKD de
la PR nº 15 à `09c4034`. FEX compilé avec la chaîne de patches de `patches/mono`.

- Compilation et édition de liens réussies avec LKD mono et sans son API tranches, avec LKD
  non mono, et avec LKD mono et son API tranches. En mono linéaire, les bancs processus
  (10/10) et concurrence (9/9) passent. Les sondes J1.6 passent en linéaire avec
  et sans mono (176/176 dans chaque mode).
- Avec `LKD_SLOT_POOL_MB=32768 LKD_SLOT_SHIFT=26`, les cinq sondes ciblées passent. Elles
  vérifient l’adresse de faute à la frontière de tranche `0x700104000000`, les codes
  `SEGV_MAPERR` et `SEGV_ACCERR` pour une tranche absente et une réserve `PROT_NONE`,
  une lecture traversant la garde hôte et un REP STOSB dans les deux sens.
- En tranches, le témoin d’isolation a livré le SIGSEGV attendu. Le banc recherche néanmoins
  une base de fenêtre linéaire précise. Le banc de concurrence rejette lui aussi les
  journaux de domaines à base nulle. Huit scénarios de concurrence terminent avec un code
  nul. Le recyclage échoue réellement au fork avec le code du témoin 30. La cause de cet
  échec reste à déterminer.
- Le lancement du bootstrapper local `RocketLeague_EAC.exe` via le runtime Obelisk
  `v26.3.0-24`, avec une copie du préfixe et le moteur des deux patches, sort avec le
  code 1. Wine journalise deux fois `wineserver: fork: Function not implemented`.
  LKD mono refuse certaines variantes du clone privé. Aucune session protégée ni maps
  Wine exploitables avec ce moteur n’ont été obtenues. La tentative d’observation
  depuis un shell invité a elle-même rencontré `Cannot fork`.

| Lancement | Pic observé | Processus mesuré par `vmmap` | Piles réservées | Gardes réservées |
| --- | ---: | ---: | ---: | ---: |
| Deux patches, réserve de 32 Gio | 10 threads dans un processus | 10 threads | 35,3 Mio | 56,2 Mio |
| Moteur installé de référence, avec collecteur de maps | 139 threads dans 11 processus | 49 threads au relevé `ps` | 528,0 Mio | 57,0 Mio |

Le relevé de référence est un échantillonnage du lancement, terminé avant une partie.
Le nombre de régions « Stack » dans `vmmap` peut différer du nombre de threads de `ps`.
Il n’y a pas eu de mesure à 300 threads. Le moteur de référence présente aussi des
réservations de 256 Mio sous « Untagged (reserved) », distinctes des piles.

La [sortie de slots_from_maps.py](slots-from-maps-wine-reference.txt) vient de sept
instantanés Wine collectés pendant un lancement séparé sur le moteur installé de référence.
Les instantanés de chaque processus n’ont pas tous été pris au même moment. À 64 Mio,
l’outil compte 65 tranches et estime 4,19 Gio de réserve et 0,11 Gio de tables.
La mesure ne couvre ni une partie ni le pic d’occupation du pool.

Le BRK de parcours livre un SIGSEGV à l’adresse invitée reconstruite. Le rejeu d’un
accès traversant deux tranches invitées adjacentes hébergées sur des tranches hôtes
disjointes reste à traiter. La traduction inverse de LKD appelle actuellement `gs_h2g`,
qui prend le mutex du pool. Son usage en contexte de signal reste à qualifier sous
charge concurrente.

## Reprise avec la PR LKD nº 15 à `eed117d`

Reconstruction après application de `slots/lkd/apply.sh` sur un checkout amont propre,
avec la couche FexDarwin mise à jour. Réserve de 32 Gio et tranches de 64 Mio.
L’invalidation distingue désormais les domaines par leur table en mode tranches.
Le banc conserve ses attentes et utilise `slots=` pour compter les identifiants distincts.

**Concurrence.** Sept scénarios sur neuf passent en tranches, dont `shared-code`.
Les neuf passent avec le moteur linéaire de référence. `recycle` sort avec le code 30
après 22 créations de domaines enfants, puis le moteur libère les 23 domaines créés,
racine comprise, et journalise `live_windows=0`. Voici toutes les lignes de stderr
correspondant à `mono:` ou `mm: slots:` pour `recycle`.

```text
lkd: mono: fork refused: 16 domains retained
```

`admission` sort avec le code 33. Sa première assertion attend `ENOSYS` sur un clone
privé avec `CLONE_CHILD_SETTID`, désormais admis par LKD. Le banc conserve cette attente.

**Wine et EAC.** `wineserver -p0` renvoie 0, et la commande séparée qui attend ensuite
`wineserver -w` atteint le délai de 15 secondes. Le lancement normal de
`RocketLeague_EAC.exe` se termine avec le code 195, également observé au lancement
avec collecteur de maps. Wine signale `c0000017` au démarrage de wineboot et
d’explorer. Les deux lancements journalisent les mêmes refus LKD.

```text
lkd: mono: fork refused: more than 64 MiB of VMAs to copy (VMA 0x110000-0x68000000)
lkd: mono: fork refused: more than 64 MiB of VMAs to copy (VMA 0x7ffffe460000-0x7ffffe79a000)
```

Aucune session protégée n’a démarré. Deux maps Wine non vides ont été collectées
pendant ce démarrage avec le moteur à tranches. La [sortie du calcul](slots-from-maps-wine-tranches.txt)
donne 11 tranches de 64 Mio, 0,81 Gio de réserve estimée et 0,03 Gio de tables.
L’échantillon couvre le démarrage interrompu.

## Reprise du 7 novembre avec la PR LKD nº 15 à `db44bbb`

Application de `slots/lkd/apply.sh` sur un checkout amont propre et reconstruction du
moteur mono. Réserve de 32 Gio, tranches de 64 Mio, limite LKD de 1 Gio de VMA
accessibles à copier au fork.

**Concurrence.** Huit scénarios sur neuf passent. `recycle` termine avec le code 0,
`created_children=40`, `released_domains=41` (racine comprise) et `live_windows=0`.
Aucun refus de fork ni épuisement des tranches n’apparaît dans son stderr.

`admission` teste désormais `0x211` (`CLONE_FS | SIGCHLD`) et conserve l’attente
`-38`. LKD rejette la combinaison dès sa validation avec `EINVAL` (`-22`).
Le témoin sort donc avec le code 33. Dans un binaire de diagnostic temporaire qui
attendait `-22`, les 40 refus d’admission injectés ensuite ont tous passé.

```text
lkd: clone flags 0x200: CLONE_FILES/CLONE_FS without CLONE_VM cannot be shared across host processes
```

**Wine et Rocket League.** Les deux essais ont reçu `WINEDEBUG=+server,+process`.
`wineserver -p0` et `wineserver -w` renvoient 0. Après le retour de `-w`, le moteur
reste actif et le superviseur arrête l’essai à 15 s (code 142). Dernières lignes
utiles de stderr.

```text
wineserver -w: 0
[mono] released domain base=0x0 slots=0x11d60e000
[mono] released domain base=0x0 slots=0x10764a000
```

Le lancement de `RocketLeague_EAC.exe` atteint l’affichage d’une fenêtre et reste
actif jusqu’à la limite de 40 s (code 142). Aucune session protégée n’a été confirmée.
Les anciens refus de fork n’apparaissent plus. Voici toutes les lignes LKD du lanceur.

```text
lkd: net: socket ioctl 0x8b01 not implemented (-ENOTTY)
lkd: net: setsockopt level 6 option 7 not implemented (-ENOPROTOOPT)
```

Dernières lignes de la trace Wine avant l’arrêt des auxiliaires par le superviseur.

```text
0024: set_queue_mask( wake_mask=00000000, changed_mask=00000000, poll_events=0 )
reset_inproc_event 662
0024: set_queue_mask() = 0 { wake_bits=00000000, changed_bits=00000000 }
wsd: window 1 base: 120 frames shown, present interval avg 45.764 min 41.663 max 66.666 ms, latency submit->shown 29.049 ms
wsd: signal 14, restoring input state and exiting
```

## Essais longs du 7 novembre avec LKD à `db44bbb`

Le banc de concurrence passe **9/9**. `admission` vérifie `EINVAL` pour `CLONE_FS`
sans `CLONE_VM`, puis `ENOSYS` pour `CLONE_SYSVSEM` au clone privé mono.
Les 40 admissions refusées par injection et les 40 forks de `recycle` passent.

```text
lkd: clone flags 0x200: CLONE_FILES/CLONE_FS without CLONE_VM cannot be shared across host processes
lkd: clone: private clone flags 0x40000 not supported in mono mode: -ENOSYS
```

Le script local de lancement prend `EAC_RUN_SECONDS` et transmet cette valeur au
superviseur. Les essais utilisent chacun une copie fraîche du préfixe et
`WINEDEBUG=+server,+process`. Le second ajoute `LKD_TRACE=2`,
`LKD_LOG_ENOSYS=1` et un relevé local des projections hôtes, une fois par seconde.
Le relevé ne compte que les tranches contenant au moins une page accessible.
Le champ `slots=` du journal identifie la table d’un domaine.

Le journal `anticheatlauncher.log` montre dans les deux essais l’initialisation du
chargeur, une réponse HTTP 304 du CDN (« No update needed »), puis
`Starting Wine module mapping` et `Launcher finished with: 210, 'Unexpected error. (#1)'`.
La fenêtre continue de traiter des événements après l’erreur jusqu’à l’arrêt
par le superviseur (code 142 dans les deux essais). Le lancement du jeu et une
session protégée n’ont pas été observés.

La trace confirme le succès de `mmap` à `0x700100000000`. Pendant le mappage du
module, le TID invité 70 reçoit quatre `EIO` de `ptrace(PTRACE_PEEKDATA, 72, …)`.
Il appelle ensuite `kill(72, SIGKILL)` avec succès et finit par `exit(0)`.
Dernière ligne `lkd:` de cette séquence.

```text
lkd: pid 72 dies of signal 9 in tid 72: sent by pid 5 (si_code 0)
```

Dans LKD, `mm/remote.c:resolve()` renvoie `ENOSYS` pour un autre PID invité en
mono. `ptrace/request.c:do_peekpoke()` transforme toute lecture de moins de huit
octets, y compris une erreur, en `EIO`. Cela explique le retour visible dans la
trace. Le thread principal du lanceur continue ensuite ses appels
`clock_gettime`, `sendmsg` et `sched_yield`. Le thread invité 69 attend par
intermittence dans `read` entre des messages de la fenêtre.

| Durée | Domaines simultanés estimés par le journal | Tranches accessibles au pic relevé | Pic RSS relevé du moteur |
| --- | ---: | ---: | ---: |
| 180 s | 11 | — | 931,2 Mio |
| 600 s | 11 | 102 sur 512 | 932,8 Mio |

Les pics sont calculés séparément. Le relevé RSS du premier essai commence après
le démarrage. Les 102 tranches représentent 6,375 Gio d’espace d’adressage hôte
et le RSS mesure la mémoire résidente du processus moteur.

Retours de la trace du run de 600 s, groupés par appel et triés par fréquence.
La campagne précédente ne collectait pas les retours de chaque appel, donc les
entrées supplémentaires sont nouvelles dans le relevé.

| Occurrences | Retour | Appel |
| ---: | --- | --- |
| 4 309 | EINVAL | `readlink` |
| 38 | ENOTTY | `ioctl 0x82307201` |
| 17 | ENOTTY | `ioctl 0x5401` |
| 12 | ENOSYS | `rseq` |
| 9 | ENOSYS | `userfaultfd` |
| 9 | EINVAL | `prctl 0x2` |
| 9 | EINVAL | `munmap` |
| 2 | ENOTTY | `ioctl 0x8b01` (déjà connu) |

`ioctl 0x8b01` (SIOCGIWNAME) et `setsockopt(IPPROTO_TCP, 7)` (TCP_WINDOW_CLAMP)
émettent chacun une ligne LKD. Rien dans la trace ne les relie à l’erreur de
mappage EAC. Les journaux complets du lanceur, de LKD et du préfixe Wine sont
conservés localement.

## Mémoire distante avec LKD à `2f6d012`

La couche LKD est reprise depuis `main` à `aa0ba24` après fusion de la PR nº 15.
Le banc passe 9/9. Le témoin supplémentaire `remote-code` écrit dans le code
privé de l’enfant déjà traduit. Il vérifie le résultat des deux processus et
l’identité du domaine invalidé. Le contrôle SMC intégral permettait déjà au
programme invité de retrouver les octets modifiés, mais l’ancien moteur échoue
à la vérification du routage. Le moteur corrigé passe aussi le témoin en mono
linéaire.

Les deux lancements avec `LKD_TRACE=2` et `WINEDEBUG=+server,+process` se terminent
avant leurs limites de 180 s et 600 s. Le bootstrapper termine avec le code 0 après
avoir journalisé `301, 'Easy Anti-Cheat successfully loaded in-game'`.
`RocketLeague.exe` s’exécute, signale que D3D11 est indisponible et annonce un
repli sur une API plus ancienne. La trace Wine enregistre ensuite sa sortie
avec le code 3. Aucune session protégée n’a été confirmée.

| Limite | Dernier relevé du moteur | Pic de domaines | Pic de tranches avec pages accessibles | Pic RSS |
| ---: | ---: | ---: | ---: | ---: |
| 180 s | 22,16 s | 12 | 110 sur 512 | 1 329,1 Mio |
| 600 s | 19,86 s | 12 | 110 sur 512 | 1 339,8 Mio |

Les temps du relevé incluent la préparation du préfixe et le lancement. Les pics
sont mesurés séparément. Chaque essai journalise 22 créations de domaines et
23 libérations, racine comprise, puis `live_windows=0`.

Par essai, les 320 `PTRACE_PEEKDATA` et 111 `PTRACE_POKEDATA` tracés réussissent.
Les 39 échecs sont des `PTRACE_POKEUSER` sur DR7 avec `EIO`.
Aucun appel `process_vm_*` n’apparaît dans les deux traces du lanceur.
Un nouveau `ENOSYS` apparaît sur `clone3` par essai, suivi d’un `clone` réussi.
Dernière ligne `lkd:` des deux essais.

```text
lkd: ptrace: POKEUSER DR7 enabling a hardware breakpoint: unsupported by the engine (EIO)
```

Le binaire des deux lancements inclut un relevé local des tranches accessibles.
Le message de trace de l’invalidation distante a été ajouté ensuite pour le
témoin ciblé. Les sorties du lanceur, les diagnostics LKD et les journaux du
préfixe sont archivés sur le Mac.

## Franchissement de tranche dans Rocket League

Les deux modes atteignent la swapchain puis échouent à l’initialisation EOS.
En mode tranches, FexDarwin reprend les 76 accès qui touchent la garde.
Voir [le désassemblage, le témoin et le comparatif OFF/ON](../../docs/phase2/resultats/rocket-league-garde-tranches.md).

## Mesures en partie occasionnelle, build 533021

Le 7 novembre, deux nouveaux essais authentifiés sur Mac Apple M5 Pro ont
joué un Casual en ligne sur le build `533021`, OFF puis ON. Le mode ON
utilise `LKD_SLOT_POOL_MB=32768` et `LKD_SLOT_SHIFT=26`. Les anciens
journaux du build 533021 contenaient les fautes de garde et les étapes du
jeu, mais aucun relevé de RSS, de threads ou de tranches.

| Mesure | Mono OFF | Mono ON, tranches |
| --- | ---: | ---: |
| Tranches accessibles au pic | S. O. | 212 / 512 |
| Tranches réservées à des domaines au pic | S. O. | 236 / 512 |
| Réserve virtuelle attribuable | S. O. | 512 tranches, 32 Gio |
| RSS au pic, processus hôte du jeu | 3 525,34 Mio | 7 581,67 Mio |
| RSS moyen en partie, processus hôte du jeu | 3 107,88 Mio | 5 644,56 Mio |
| RSS au pic, somme des moteurs hôtes | 4 134,06 Mio | 7 581,67 Mio |
| RSS moyen en partie, somme des moteurs hôtes | 3 411,67 Mio | 5 644,56 Mio |
| Franchissements de garde émulés | 0 | 91 |
| Domaines simultanés au pic | 11 | 11 |
| Threads hôtes au pic, somme des moteurs | 164 | 128 |
| Threads hôtes au pic, processus hôte du jeu | 76 | 128 |

Les pics sont les maxima des relevés à environ 1 Hz. Le relevé OFF commence
36,35 s après l’ouverture de `Launch.log`, avant le matchmaking. Les pics
OFF portent sur la période échantillonnée. Le RSS et les threads sont lus
via `PROC_PIDTASKINFO` sur les moteurs FexDarwin. Le plus gros processus
OFF pendant la partie porte le jeu, les autres moteurs sont compris
uniquement dans les lignes agrégées. Une somme de RSS peut compter des
pages partagées plusieurs fois. En OFF, le nombre de domaines est estimé
par le nombre de processus hôtes FexDarwin simultanés. ON utilise
`lkd_mono_live_windows()`.

Le RSS moyen est la moyenne arithmétique des relevés de la partie observée.
OFF couvre 420,72 s entre les marqueurs d’ouverture et de fin de session
protégée (419 relevés). ON couvre 114,74 s de l’ouverture de la session
protégée à la fermeture de la connexion au serveur, suivie du retour au
menu (115 relevés). Le journal ON ne contient pas de marqueur de fin de
session protégée. Les deux essais ont été arrêtés après la partie, à
577,92 s et 351,01 s.

Une tranche accessible contient au moins une page hôte dont la protection
Mach diffère de `VM_PROT_NONE`. Les tranches réservées à des domaines
comprennent les tranches actives et celles retirées mais encore détenues
par leur domaine. Aucune tranche retirée n’a été observée pendant ce
relevé. Le pool a 512 tranches attribuables, plus une garde finale et une
marge d’alignement dans la réservation Mach brute. Aucune garde fatale
n’a été journalisée.

L’instrumentation ON est locale à la qualification et échantillonne le
pool depuis FexDarwin, avec les bibliothèques FEX et LKD du build qualifié.
Les relevés numériques sont dans `~/logs/obelisk-pr16-casual-mesures-YFKfIG`.
