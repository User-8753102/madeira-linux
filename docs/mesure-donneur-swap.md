# Mesure donneur / swap sur iPhone 18 Pro Max (Madeira 0.2.183)

Build 0.2.183 (183), installée le 2 décembre 2026 sur l'iPhone 18 Pro Max. Le jeu tourne sous Wine Linux.

## Avant de commencer (une seule fois)

L'iPhone n'a ni Rocket League ni son préfixe Linux depuis l'installation neuve. Seul le runtime Linux est présent.

1. Dans Madeira, installer Rocket League (Epic) et le régler sur **Engine › Wine Linux** dans Game details.
2. Lancer le jeu une première fois par StikDebug, jusqu'au menu, puis le quitter. Cette partie crée le préfixe
   (wineboot) et compile les shaders : elle ne compte pas dans la mesure.
3. Réglages du jeu identiques pour les 3 passes (résolution, FPS, qualité). Ne plus y toucher.

## Les 3 passes

Réglages › Runtimes › Wine Linux, **avant** chaque lancement :

| Passe | Swap | Donated memory | Memory guard |
|---|---|---|---|
| A : rien | Off | Off | 512 MB left |
| B : donneur | Off | 4 GiB | 512 MB left |
| C : donneur + swap | 8 GiB | 4 GiB | 512 MB left |

Le swap 8 GiB demande au moins 12 GiB libres sur l'iPhone : sinon Madeira refuse le lancement et le dit.

Pour chaque passe :

1. Fermer Madeira dans le sélecteur d'apps (un moteur Wine Linux par lancement de l'app).
2. Mêmes conditions à chaque fois : iPhone branché sur le même chargeur, batterie au-dessus de 80 %,
   mode économie d'énergie désactivé, luminosité identique, iPhone posé à froid depuis 5 minutes, mêmes apps ouvertes en
   arrière-plan (idéalement aucune).
3. Lancer Madeira par **StikDebug** (pas Xcode), puis Rocket League.
4. Même scène : **2 matchs en ligne Occasionnel (2v2)**, joués à la suite, même serveur (région) à chaque
   passe. C'est en ligne que Twenty voit les chutes et la latence ; Free Play ne relit pas le swap.
   Noter le ping affiché par le jeu au début et à la fin de chaque match.
   Même manette, même façon de jouer.
5. Quitter le jeu par le menu de Madeira. Noter l'heure, et si l'app a été fermée par iOS ou si
   le garde-fou a arrêté le jeu.

Si iOS ferme Madeira pendant une passe, le CSV est quand même gardé (écrit et synchronisé chaque seconde).

## Récupérer et comparer (par câble, sur le Mac)

```bash
python3 tools/obelisk/compare-metrics.py pull .local/mesure-2026-12-02 --device <UDID>
```

```bash
python3 tools/obelisk/compare-metrics.py .local/mesure-2026-12-02
```

Une colonne par passe. Les secondes de chargement sont exclues des colonnes FPS et image.

Ce qu'on cherche : en passe A ou C, des secondes avec `disk_read_mib_s` au-dessus de 0 en même temps que
`frame_max_ms` au-dessus de 50 (relecture du swap = chute). Le 28/11, le swap avait reçu environ 2,1 Gio pendant le
chargement de RL ; avec 4 Gio de donneur, tout cela devrait tenir dans le donneur (passe B), donc plus aucune
relecture disque en match. Hypothèse à vérifier.

## Ce que contient chaque ligne du CSV

`Documents/logs/obelisk-linux-game-<UUID>.metrics.csv`, une ligne par seconde. L'en-tête indique le swap,
le donneur demandé et obtenu et le garde-fou de la passe.

- Mémoire de l'app : `footprint_mib` (phys_footprint, ce que jetsam compte), `available_mib`
  (os_proc_available_memory, la marge avant la limite), resident, compressed.
- Mémoire du téléphone : `free_mib`, speculative, inactive, compressor (host_statistics64), compressions/s.
- LKD : `donor_used/peak/total_mib` (pool donné), `swap_file_mib` (blocs du fichier swap sur le disque).
- Disque : `disk_read_mib_s`, `disk_written_mib_s` (tout le processus, donc le swap mais aussi les
  lectures du jeu ; LKD n'a pas de compteur d'octets swap propre), pageins/s.
- Images : `fps_shown` (images affichées), `fps_game` (images du jeu), p50/p95/p99/max en ms,
  nombre d'images au-dessus de 33, 50 et 100 ms, `frames_age_s` (âge du relevé des images : une valeur
  élevée veut dire que le fil principal était bloqué).
- État : thermique, batterie, mode économie, étape de chargement, `guard` (1 après déclenchement).

Le journal moteur (`obelisk-linux-game-<UUID>.log`) garde aussi son relevé `[obelisk-hello] relevé`
à 1 Hz, utile en recoupement.

## Garde-fou mémoire

iOS ferme Madeira quand son empreinte atteint la limite de l'appareil (environ 6 Go relevés sur le 18 Pro Max, ADR-0042).
Le donneur et le swap ne comptent pas dans cette limite. Quand il reste moins que la marge choisie (2 relevés
de suite, à 0,25 s d'écart), Madeira demande à Wine de tuer le jeu (`wineserver -k`, vérifié chaque
seconde par le script invité). C'est donc le jeu qui s'arrête, et l'app reste ouverte. Une montée plus rapide que ce délai
(environ 1 à 2 s) peut encore déclencher jetsam : non mesuré.
