// Sonde de l'espace d'adressage (ADR-0009). Code C partagé entre l'app iOS et le CLI macOS.
// Rien n'est exécuté : la sonde réserve des plages sans accès (PROT_NONE, protection
// maximale NONE, comme empty_range() de LKD), puis les libère toutes.
#ifndef VAPROBE_H
#define VAPROBE_H

#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Écrit le rapport complet (texte, une mesure par ligne) dans un tampon alloué par malloc.
// L'appelant libère le résultat avec free(). Renvoie NULL si la mémoire manque.
char *vp_run_report(void);

#ifdef __cplusplus
}
#endif

#endif
