# Table de tranches · ADR-0009, option C

Espace invité clairsemé pour iOS : l'invité garde ses 2^47 octets, et l'hôte ne donne des
adresses qu'aux tranches (64 Mio par défaut) où l'invité a des pages accessibles. Patches privés, à usage
éducatif, non proposés à FEX ni à voile-lkd.

| Fichier | Rôle |
| --- | --- |
| `guest_slots.h/.c` | Réserve hôte, table et table inverse par espace, `gs_map`/`gs_unmap`, `gs_g2h`, `gs_h2g`, `gs_contig`, `gs_check`. C, pour LKD et fexdarwin. |
| `fex/GuestSlots.h` | Séquences JIT (émetteur ARM de FEX) : traduction, contrôle d'un pointeur hôte qui avance. |
| `fex/fex-tranches.patch` | Patch FEX après J1.6 : `ToHost`, `CheckWalk`, `GuestSpanOrSlow`, push/pop, atomiques, REP, vecteurs, dispatcher, `G2H`/`H2G`. |
| `fex/apply.sh` | Applique J1.6 puis ce patch à FEX `fa0eef3`. |
| `fex/check-build-linux-arm64.sh` | Compile FEXCore pour Linux arm64 avec les chemins Darwin forcés (preuve de compilation, hors Mac). |
| `../.github/workflows/slots.yml` | CI macOS arm64 : tests et code émis par FEX, en natif. |
| `tools/slots_from_maps.py` | Tranches, réserve et tables nécessaires, d'après des `/proc/<pid>/maps` invités. |
| `tests/` | Tests unitaires, essai aléatoire, séquence JIT exécutée, code émis par FEX exécuté. |

## Tests

```sh
slots/run-tests.sh /tmp/slots                    # hôte + arm64 (natif ou qemu-aarch64-static)
FEX_SRC=/chemin/FEX-fa0eef3 slots/run-tests.sh   # + code émis par l'émetteur FEX
slots/fex/check-build-linux-arm64.sh /tmp/fex-propre /tmp/fex-build
```

`GS_TEST_SHIFTS` choisit les tailles de tranche testées (défaut : 21 24 26 30).

Résultats :
- 2026-11-05, conteneur Linux x86-64 et qemu-aarch64 8.2.2 : tous les tests passent, 200 000
  opérations aléatoires sans casser l'invariant, FEXCore compile avec le patch.
- 2026-11-06, CI `slots.yml` sur macos-15 arm64 (macOS 15.8.2, natif) : bibliothèque (réserve
  `vm_map` Darwin), essai aléatoire et séquence JIT pour les quatre tailles de tranche, plus le
  code émis par FEX exécuté en page `MAP_JIT` (`docs/phase2/resultats/j23/slots-macos-ci.txt`).
- **Rien n'a encore tourné sur iPhone**, et aucune mesure de performance n'existe.

## Géométrie
Choisie à la création de la réserve : `gs_pool_create_ex(octets, shift, &p)`, tranche de
2^shift avec shift dans [21, 30], 26 par défaut. La table inverse prend le plus petit
rev_bits dans [9, 20] tel que 2^rev_bits ≥ tranches + 2. fexdarwin recopiera
`gs_pool_shift` et `gs_pool_rev_bits` dans `FEXCore::GuestSlotShift` et `GuestSlotRevBits`,
et le JIT s'arrête net si elles sont hors bornes.

| shift | tranche | table par espace (adresses) | tranches pour 16 Gio |
| --- | --- | --- | --- |
| 21 | 2 Mio | 512 Mio | 8192 |
| 24 | 16 Mio | 64 Mio | 1024 |
| 26 | 64 Mio | 16 Mio | 256 |
| 30 | 1 Gio | 1 Mio | 16 |

Pour choisir sur des données réelles : `slots/tools/slots_from_maps.py maps1.txt [maps2.txt…]`
lit les `/proc/<pid>/maps` des processus invités (un fichier par processus) et donne, pour chaque
taille de tranche, le nombre de tranches, la réserve et les adresses prises par les tables.
Le bootstrapper EAC ne demande que 4 Kio à chacune de ses dix adresses (`0x7001'0000'0000` à
`0x700a'0000'0000`, pas de 2^40 ; voile-lkd `lkd/docs/requests/wine-6.md`), soit une tranche
par adresse.

Une petite tranche gaspille moins de réserve, puisque chaque îlot de pages accessibles en prend
au moins une, mais sa table coûte plus d'adresses. Une grande tranche fait l'inverse.

## Le mode, en bref
- Activé quand `FEXCore::GuestSlotTable != 0` à la génération du code ; sinon le code émis est
  celui de J1.6, inchangé.
- Le code émis contient la géométrie de la réserve : il ne vaut que pour cette réserve.
- `GUESTBASE` (x24) contient la table de l'espace. Accès : `lsr ; cbnz ; lsr ; ldr ; cbz ; add`,
  BRK `0x6000|reg` si la tranche n'a pas d'hôte (même convention que J1.6).
- Invariant : la tranche hôte qui suit une tranche active est inactive ou porte la tranche
  invitée suivante du même espace. Un débordement faute donc toujours, sans toucher un autre
  espace, et `gs_h2g` retrouve l'adresse invitée.
- Les projections invitées `PROT_NONE` (réserves de Wine) ne consomment aucune tranche : LKD
  n'appelle `gs_map` qu'au moment de donner un accès.
- Pointeurs hôtes qui avancent (REP lent, éléments vectoriels) : table inverse de l'espace,
  BRK `0x6200|0x100 (pas négatif)|0x20 (écriture)|reg` à la sortie de la suite.

## Reste à faire (voile-lkd, fexdarwin)
État au 2026-11-06 : le point 1 est écrit dans `slots/lkd/voile-lkd-tranches.patch` (mode mono
seulement, activé par `lkd_config.guest_slot_pool_bytes` ou `LKD_SLOT_POOL_MB`), testé par
`test_mm_slots` sur macOS (CI `lkd-slots.yml`). Il reste dans LKD : `gs_unmap` quand une tranche
n'a plus de page accessible (aujourd'hui une tranche garde son hôte jusqu'à la fin de l'espace),
un objet hôte pour la mémoire partagée anonyme répartie sur deux suites (refusée par `-ENOMEM`),
et le passage de la suite générique de voile-lkd en mode mono. Le point 2 est confié à Codex
(prompt `espace-ios/prompt-codex-fexdarwin-tranches.md`, patch `slots/fexdarwin/`).

1. LKD `mm` : réserve et espace par `mm`, `gs_map` dans `mm_host_protect`, `gs_unmap` quand une
   tranche n'a plus de page accessible, `lkd_g2h` et les copies tranche par tranche (`gs_contig`).
   Points relevés dans voile-lkd `9a210e6` + J1.6 (lecture du code, rien de modifié) :
   - `lkd/include/lkd/lkd.h:40-41` : `lkd_g2h` et `lkd_h2g` sont linéaires (`lkd_guest_base + g`).
     `lkd_g2h` passe à `gs_g2h`, `lkd_h2g` à `gs_h2g`.
   - `lkd/src/mm/window.c` : `mm_window_reserve` devient la création de la réserve et de
     l'espace ; `mm_host_reset` et `mm_host_protect` découpent la plage par tranche et appellent
     `gs_map` avant de donner un accès.
   - `lkd/src/core/usermem.c:171,180,207,223` : copies et CAS, à découper avec `gs_contig` ;
     `:104,109` : adresse de faute hôte vers invitée (`gs_h2g`).
   - `lkd/src/net/sockmsg.c:61,177,263` et `lkd/src/fs/file.c:123` : une iovec ou un bloc d'E/S
     par suite contiguë.
   - `lkd/src/mm/mm.c` (`mm_h` ×10, `lkd_h2g` à la ligne 1355), `remap.c` (`mach_vm_remap`,
     `mmap` partagés ×9), `sys.c` (×7), `watch.c` (alias de pages gardées) : opérations hôtes sur
     une plage, à découper par suite contiguë.
   - `fork` : la réserve est héritée à la même adresse (`VM_INHERIT_COPY`), la table aussi (copie
     privée). Le mutex de la réserve doit être pris dans `lkd_mm_fork_prepare`.
2. fexdarwin : `GuestSlotTable`, `GuestSlotPoolBase`, `GuestSlotShift`, `GuestSlotRevBits` et
   `GuestSlotH2G` avant de créer le cœur.
   Le gestionnaire de signal doit traiter le BRK `0x62xx` (retraduire l'adresse invitée puis
   reprendre, ou livrer SIGSEGV) et les fautes hôtes via `gs_h2g`. Pour le BRK `0x6000`, il doit
   choisir `SEGV_ACCERR` si une VMA invitée couvre l'adresse (réserve `PROT_NONE` sans hôte) et
   `SEGV_MAPERR` sinon.
3. Qualification sur le Mac avec une réserve limitée au budget iOS : sondes J1.6, oracle natif,
   tests mono, `highalloc` à `0x7001'0000'0000`, microbenchmarks comparés à J1.6.

## Limites connues
- Un accès à cheval sur deux tranches invitées voisines posées sur des tranches hôtes non
  contiguës faute à tort. C'est le cas d'un bloc de code (CRC), d'un élément REP ou d'un
  vecteur. Le gestionnaire devra le rejouer.
- Chargement ou stockage vectoriel masqué avec un masque nul sur une tranche sans hôte : faute
  en trop.
- Une écriture concurrente avec `gs_unmap` sur la même tranche peut toucher la tranche retirée.
  Elle reste dans le même espace, donc sans fuite entre processus.
- Le cache de code sur disque n'est pas adapté (il est déjà désactivé sur iOS, J2.2).
- Mode mono (PR #5) : une table par domaine. `GuestSlotTable` est encore une variable globale,
  à rendre par domaine comme `GuestBase`.
