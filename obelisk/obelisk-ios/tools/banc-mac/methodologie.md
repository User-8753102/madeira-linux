# Banc d’occupation de l’arène JIT — 15 novembre 2026

Mac arm64, ObeliskHello avec fexdarwin, LKD mono et tranches, Neptune/DXMT natif
sur macOS. Le banc emploie une seule région RX/RW de 1 152 Mio, avec
`MULTIBLOCK=0`, `OBH_CONTEXT_CAPS=4`, limite de 128 Mio pour le jeu,
`LKD_RAM_BUDGET_MB=4500`, `LKD_SWAP_MIN_MB=1`, `LKD_FS_CACHE=1`,
swap à 8 Gio et décrochage futex. `OBH_GAME_GENERATION` distingue les
deux essais. Le jeu et l’anti-triche sont ceux du jeu installé sur le Mac.
Les deux départs emploient une copie du même préfixe.

L’instrumentation reprend les hooks d’allocation et de restitution du
recensement de Claude. `OnCodeBufferAllocated` associe chaque génération
à un identifiant de contexte. Le shim LKD fournit le dernier PID invité
(tgid) et le nom du thread principal observé. « Terminé » correspond au
démantèlement du domaine mono. « Sans activité observée » correspond à
60 s sans émission de code ni appel système échantillonné. Le code
traduit peut continuer à s’exécuter entre ces observations. Les
allocations fixes que FEX ne publie pas comme générations restent
dans la catégorie sans attribution.

Le délai de retrait d’une génération peut différer de celui de sa
restitution à l’arène. Les deux compteurs sont relevés séparément.
La fragmentation est `1 - plus grand bloc libre / octets libres`.
Les octets compilés sur 60 s comptent le trafic d’émission, y compris
les recompilations. Ils peuvent dépasser largement la taille de
l’arène. Ce relevé ne permet pas de calculer le volume distinct de
code exécuté sur ces 60 s.

Les journaux d’authentification et la sortie du banc transitent par
des tubes nommés. Le lanceur consomme son fichier privé d’arguments,
et les journaux conservés filtrent les champs d’authentification.
Les marqueurs manuels restent distincts des événements du jeu.
