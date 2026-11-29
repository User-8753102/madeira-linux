# JetsamProbe

Sonde autonome pour comparer la limite de mémoire anonyme et la projection
partagée d’un fichier sur l’iPhone. Les cibles diffèrent uniquement par leurs
entitlements mémoire et ont toutes `get-task-allow` pour StikDebug.

| Cible | Droits supplémentaires |
| --- | --- |
| `JetsamBase` | Aucun |
| `JetsamIML` | IML |
| `JetsamIMLEVA` | IML, EVA |
| `JetsamDebugMemory` | IML, increased-debugging-memory-limit |
| `JetsamHenge` | IML, EVA, dynamic-codesigning, relevés dans l’IPA |

Construire et signer via XcodeGen puis `xcodebuild`, comme VaProbe. Aucun
lancement depuis le débogueur Xcode. Relever les entitlements effectivement
signés avec `codesign -d --entitlements :-`.

Lancer un seul essai par processus. Utiliser `jetsam MODE normal` comme
arguments de lancement avec `devicectl`, où 0 désigne l’anonyme aléatoire,
1 l’anonyme compressible et 2 le fichier. Pour StikDebug, sélectionner
l’app depuis StikDebug puis le bouton correspondant à l’essai. Le test
n’est accepté en mode StikDebug que si XNU signale `CS_DEBUGGED`.
On peut également déposer le numéro de mode dans
`Documents/armed-stik.txt` avant de lancer la sonde depuis StikDebug.

Les lignes CSV sont persistées par `fsync`. Les unités sont l’octet et la
nanoseconde. `check` contient la taille de page sur `start`, le statut de
débogage décalé de 1 sur `debug_status`, la somme des premiers octets sur
`file_read` et le nombre d’octets non nuls après la perforation.
Un journal tronqué prouve le dernier palier persisté. La cause de l’arrêt
vient du rapport système, si disponible.

L’anonyme remplit toutes les pages de chaque palier. Le fichier est créé
dans le dossier temporaire et délié immédiatement. La sonde exige
11 Gio libres, synchronise chaque palier et sépare le temps d’écriture de
celui de synchronisation. Elle déprojette le fichier avant de remapper le
premier Gio pour la relecture, ce qui peut encore servir des pages en cache.
La vérification du trou relit chaque octet du premier Gio.
