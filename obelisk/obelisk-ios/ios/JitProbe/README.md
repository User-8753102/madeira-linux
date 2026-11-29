# JitProbe — test de faisabilité JIT sur iOS (phase 2, J2.1)

Petite app iOS qui répond à **une** question du plan : sur un iPhone réel, peut-on obtenir une
région mémoire exécutable via le protocole de débogueur de StikDebug, y écrire du code arm64
et l'exécuter ? C'est le préalable à tout portage de FEX. Ce n'est **pas** un portage de FEX.

## Ce que l'app fait

Au bouton « Lancer le test », si un débogueur est bien attaché :
1. demande au débogueur d'allouer une région RX de 16 Ko : `JIT26PrepareRegion(NULL, taille)`
   (helper `brk #0xf00d`, protocole StikDebug). On passe `NULL` exprès : une page qu'on
   allouerait soi-même resterait en RW et ne serait jamais exécutable ;
2. crée un alias inscriptible (`vm_remap`) pour écrire sans casser W^X ;
3. y écrit `mov w0, #0x42 ; ret` et invalide le cache d'instructions ;
4. se détache (`JIT26Detach`) ;
5. appelle la région et vérifie qu'elle renvoie `0x42`.

Vert = le JIT marche. Rouge = il échoue. Orange = JIT pas activé (rien n'est exécuté).

Sécurité : l'app ne lance le `brk` que si `CS_DEBUGGED` **et** `P_TRACED` sont vrais (un
traceur réellement attaché, pas seulement le drapeau qui reste levé après détachement). En
dernier recours, un gestionnaire SIGTRAP intercepte un `brk` resté sans réponse et renvoie
NULL au lieu de laisser l'app être tuée.

## Compiler

- **Simulateur (test de compilation)** : `./build.sh`, ou le workflow GitHub `ios-jitprobe`.
  Le JIT ne s'y exécute pas (le chemin est bloqué sur simulateur), ça vérifie juste que ça
  compile.
- **Appareil réel (le vrai test)** : il faut une build **signée en développement**, car le JIT
  dépend de l'entitlement `get-task-allow`. Une build App Store ne l'a pas et ne peut pas
  faire de JIT.
  1. `xcodegen generate` dans ce dossier.
  2. Ouvrir `JitProbe.xcodeproj` dans Xcode.
  3. Xcode > Settings > Accounts : se connecter avec le compte Apple (le CI ne peut pas le
     faire, la signature reste locale).
  4. Choisir l'iPhone comme cible et lancer.

## Utiliser sur l'iPhone

Prérequis StikDebug (sinon rien ne s'attache et le test reste orange sans explication) :
fichier d'appairage importé, LocalDevVPN connecté (pas en cellulaire), DDI montée.

1. Installer l'app depuis Xcode, puis **arrêter la session de débogage de Xcode** et relancer
   l'app depuis l'écran d'accueil. lldb (le débogueur de Xcode) tient `CS_DEBUGGED`/`P_TRACED`
   mais ne sert pas le protocole `0xf00d`, et empêche StikDebug de s'attacher en même temps.
2. Installer StikDebug sur l'appareil.
3. Dans JitProbe, toucher « Activer JIT (StikDebug) » (ouvre `stikdebug://enable-jit`).
4. Revenir dans JitProbe, toucher « Lancer le test » (juste après l'attachement : le JIT doit
   être réactivé avant chaque test).

## Hypothèses à vérifier sur appareil ([À TESTER])

Ce code suit la doc de StikDebug (`INTEGRATION.md`), l'analyse de madeira
(`docs/research/madeira-jit.md`) et des primitives iOS connues, mais rien n'a encore été
exécuté sur un iPhone :
- la convention exacte des helpers `brk` (confirmée par la source, pas encore vue tourner) ;
- que `vm_remap` fournisse un alias RW utilisable d'une région rendue RX par le débogueur
  (madeira le fait en production, à confirmer chez nous) ;
- la détection `CS_DEBUGGED` + `P_TRACED` ;
- la taille de région maximale accordée (fait partie de J2.1 ; aucune limite documentée, à
  mesurer ; l'adresse RX doit rester sous 64 Gio). La mémoire disponible
  (`os_proc_available_memory`) est un autre jalon, J2.3.

Le résultat affiché par l'app sur un vrai appareil est la mesure qui tranche.

## Sources
- Protocole JIT : StikDebug/StikJIT `INTEGRATION.md`.
- Contraintes iOS 26 (TXM/SPTM, get-task-allow, région préparée avant détachement) : plan,
  SRC 6.
