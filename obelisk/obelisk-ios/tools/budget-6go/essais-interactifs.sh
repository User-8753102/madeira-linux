#!/bin/bash
# Essais interactifs de la suite 12 (budget 6 Gio), à lancer quand Twenty est devant le Mac.
# Usage : essais-interactifs.sh [ESSAI]...   (par défaut : mb0 mb0-migr)
#
# Chaque essai est un lancement Epic authentifié en mono ON avec le moteur patché (patches/budget-6go), dans
# /tmp/obelisk-6go/mesure (copie des scripts de mesure de la suite 11, moteur /tmp/obelisk-6go/diagnostic-on).
# Action humaine à chaque essai : depuis le menu, lancer Free Play sur Outlaw Oasis (réglages inchangés), voiture
# immobile. Le témoin prend la capture à +120 s puis arrête le jeu. Compter 6 à 8 minutes par essai.
#
#   mb0        MULTIBLOCK=0 seul : référence du nouveau build, doit retrouver 5,8 Gio pour le jeu
#   mb0-migr   MULTIBLOCK=0 + OBELISK_JIT_MIGRATE=1 : gain du patch de migration
#   migr       OBELISK_JIT_MIGRATE=1 avec le multibloc (facultatif, gain attendu plus grand, ADR-0012 l'écarte)
#
# Aucun jeton ni code d'échange n'est journalisé (même lanceur que la suite 11). EAC et EOS ne sont pas modifiés.
set -u
M=/tmp/obelisk-6go/mesure
[ -x "$M/run-variant.sh" ] || { echo "dossier de mesure absent : $M" >&2; exit 2; }
[ $# -gt 0 ] || set -- mb0 mb0-migr
for essai in "$@"; do
    case $essai in
    mb0) vars=("OBELISK_FEX_ARGS=--fex-config MULTIBLOCK=0") ;;
    mb0-migr) vars=("OBELISK_FEX_ARGS=--fex-config MULTIBLOCK=0" OBELISK_JIT_MIGRATE=1) ;;
    migr) vars=(OBELISK_JIT_MIGRATE=1) ;;
    *) echo "essai inconnu : $essai" >&2; exit 2 ;;
    esac
    echo "== $essai : lancer Free Play (Outlaw Oasis) dès le menu"
    (cd "$M" && ./run-variant.sh "$essai" "${vars[@]}")
    python3 "$M/resume.py" "$M/runs/$essai"
    S=$(cat "$M/runs/$essai/freeplay-start" 2>/dev/null || echo 0)
    python3 "$M/analyse-jit.py" "$M/runs/$essai/jit.log" 1e18 "$S" | tail -12
    grep -c ' migrate ' "$M/runs/$essai/jit.log" | sed 's/^/migrations : /'
done
