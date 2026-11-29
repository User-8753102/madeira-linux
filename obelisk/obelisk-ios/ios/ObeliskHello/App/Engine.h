#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Taille de la région JIT demandée à StikDebug. Elle compte en entier dans phys_footprint dès sa
// préparation (mesure J3.1 : 512 Mio -> 530 Mio pour un hello). Liste libre : FEX rend ses tampons.
enum { OBH_ARENA_SIZE = 256 * 1024 * 1024 };

// Ajoute à l'arène une région RX (jusqu'à 8, appeler avant obh_run). Ouvre l'arène sur la région RX préparée par StikDebug (alias RW par vm_remap).
// Renvoie NULL si tout va bien, sinon un message ; details reçoit le relevé Mach.
const char *obh_arena_open(void *rx, size_t size, char *details, size_t capacity);
size_t obh_arena_used(void);
int obh_region_count(void);
// Place gardée en zone basse pour l'arène JIT : réservée au lancement de l'app, rendue juste avant StikDebug.
uintptr_t obh_reserve_low(size_t bytes);
void obh_release_low(void);
size_t obh_region_size(int i);
void obh_probe_jit_regions(const char *path, void *(*prepare)(void *, size_t));
void *obh_region_rx(int i);
void *obh_region_rw(int i);

// Taille maximale d'un tampon de code FEX dans l'arène (8 Mio par défaut ; 0 : plafond de FEX, 512 Mio).
void obh_set_code_cache_max(size_t bytes);
// Appelée avant une sortie forcée du moteur (arène JIT épuisée) : nettoyage des fichiers privés.
void obh_set_exit_cleanup(void (*fn)(void));
// Étape atteinte et état thermique (ProcessInfo.ThermalState), repris dans chaque relevé.
void obh_set_stage(const char *name);
void obh_set_thermal(int state);

// LKD (15 nov.) : nouveau budget RAM des allocations éligibles au swap, en Mio (0 : tout nouveau bloc au fichier).
void lkd_set_ram_budget_mb(uint64_t mib);

typedef void (*obh_done_fn)(void *context, int status);

// Lance fexdarwin (LKD mono + tranches) sur un thread dédié. Une seule fois par processus :
// LKD ne se réinitialise pas. argv est l'argv invité (argv[0] = chemin de l'ELF dans l'invité).
// swap_mb = 0 désactive le fichier swap. Les sorties de l'invité et de l'hôte vont dans log_path.
// done est appelé (depuis un thread quelconque) avec le statut de sortie de l'invité.
int obh_run(const char *rootfs, const char *log_path, const char *const *argv, int swap_mb,
            obh_done_fn done, void *context);

#ifdef __cplusplus
}
#endif
