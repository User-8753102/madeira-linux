# Rocket League · Occupation de l’arène JIT sur le banc Mac

## Résultat principal

La lenteur se reproduit sur le banc Mac. Avec l’arène de 1 152 Mio et la
règle 1/16, le menu produit en moyenne 1,20 présentation/s et le Jeu libre
1,38. Le contexte RocketLeague.exe occupe 81–82 % des tampons vivants.
Autoriser les générations de 128 Mio réduit temporairement les rotations
pendant le chargement, mais remplit ensuite l’arène. Au menu, la génération
courante n’occupe plus que 6,02 Mio et le jeu jette 34,25 générations/s.

| Mesure | 1/16 · menu | 1/16 · Jeu libre | Jusqu’à 128 Mio · menu |
| --- | ---: | ---: | ---: |
| Fenêtre entre premier et dernier relevé | 10,3 s | 87,7 s | 20,6 s |
| Présentations/s moyennes du relevé | 1,20 | 1,38 | 0,24 |
| Arène occupée au dernier relevé | 782,00 Mio | 841,77 Mio | 1 061,59 Mio |
| Contexte RocketLeague.exe | 633,31 Mio (81,0 %) | 693,08 Mio (82,3 %) | 912,91 Mio (86,0 %) |
| Contextes terminés | 0 Mio | 0 Mio | 0 Mio |
| Aucune activité observée sur 60 s | 76 Mio (9,7 %) | 136 Mio (16,2 %) | 136 Mio (12,8 %) |
| Plus grand bloc libre | 222,14 Mio | 165,06 Mio | 41,25 Mio |
| Fragmentation externe | 40,0 % | 46,8 % | 54,4 % |
| Génération courante du jeu | 21,66 Mio | 19,30 Mio | 6,02 Mio |
| Générations du jeu retirées/s | 7,86 | 9,94 | 34,25 |
| Générations du jeu rendues/s | 7,95 | 9,94 | 34,39 |
| Code émis par le jeu sur les 60 s précédentes | 5 651 Mio | 11 408 Mio | 10 271 Mio |

Les volumes correspondent aux tampons encore réservés, y compris les
générations retirées mais retenues. Le trafic d’émission sur 60 s inclut les
recompilations et, au menu, peut déborder sur le chargement précédent. Il ne
mesure pas la taille des blocs distincts récemment exécutés. La moyenne de
présentations/s utilise les relevés de WSD dans chaque fenêtre.

## Les dix premiers contextes

Instantané de fin de chaque fenêtre, en Mio. Pour le jeu et wineserver, la
ligne indique aussi le débit de retrait de générations sur la fenêtre.
Les autres contextes de ce tableau ont un débit inférieur à 0,01/s. L’ID
est celui du contexte et distingue les deux instances de winedevice.

| Contexte | 1/16 · menu | 1/16 · Jeu libre | Jusqu’à 128 Mio · menu |
| --- | ---: | ---: | ---: |
| 23 · RocketLeague.exe | 633,31 · 7,86/s | 693,08 · 9,94/s | 912,91 · 34,25/s |
| 10 · services.exe | 40 | 40 | 40 |
| 18 · winedevice.exe | 24 | 24 | 24 |
| 14 · plugplay.exe | 20 | 20 | 20 |
| 12 · winedevice.exe | 16 | 16 | 16 |
| 20 · explorer.exe | 16 | 16 | 16 |
| 22 · rpcss.exe | 16 | 16 | 16 |
| 1 · sh | 4 | 4 | 4 |
| 4 · wineserver | 4 · 0,10/s | 4 · 0,00/s | 4 · 0,00/s |
| 16 · svchost.exe | 4 | 4 | 4 |

Le lanceur RocketLeague_EAC a eu son propre contexte. Le chargement
d’EAC (301) est apparu dans les journaux du lancement des deux passages.
Le contexte du lanceur était terminé et ses générations avaient été
rendues avant les instantanés du menu. Les allocations fixes non
attribuées valent 0,69 Mio dans les trois instantanés. Les sommes des
contextes correspondent exactement à l’occupation de l’allocateur.

## Ce que permet de conclure l’essai

La règle 1/16 explique la petite taille des nouvelles générations avec
300 à 370 Mio libres. La modifier ne suffit pas à réduire durablement
les recompilations. Dans la variante 128 Mio, le jeu passe par des
générations de 128 Mio aux relevés de 67 à 83 s. Au relevé de 103 s,
l’arène est déjà à environ 1 081 Mio, avec environ 71 Mio libres.
Sous la réserve de 96 Mio, la règle de repli redonne des générations
d’environ 4 à 5 Mio. De 103 à 480 s, le jeu retire environ 38,9
générations/s pendant la transition. L’échantillonnage ponctuel du Mac
retrouve GenerateIR et CompileCode dans les piles.

136 Mio constituent une borne supérieure observée pour les contextes
sans activité détectée depuis 60 s. Ce chiffre ne garantit pas qu’ils
soient libérables et ne dit rien sur la taille du bloc contigu récupéré.
Le jeu garde à lui seul environ 913 Mio au menu de l’essai 128 Mio.
Un prototype d’éviction du code froid dans FEX est justifié, à commencer
par l’instrumentation des références aux générations retirées et de
l’exécution récente. Voir l’ADR proposé.

## Limites

La règle 1/16 a atteint le Jeu libre, confirmé visuellement à +384,2 s.
Le lanceur s’est arrêté à sa limite initiale de 480 s. La fenêtre de
télémétrie confirmée ne couvre que 87,7 s entre instantanés, contre les
120 s demandées. La variante 128 Mio a atteint le menu après environ
huit minutes. La navigation était trop lente pour entrer en Jeu libre,
y compris lors de la tentative manuelle. L’essai a été arrêté vers dix
minutes et ne donne donc aucune mesure dans cette phase.

Les marqueurs du jeu n’ont pas été émis dans le tube du banc. Les
phases ont été confirmées à l’écran, par l’utilisateur pour la première
et par observation du menu pour la seconde. La comparaison concerne les
fenêtres effectivement atteintes. Les archives et le code du banc sont
conservés à côté des journaux. Aucun essai n’a été lancé sur l’iPhone.
