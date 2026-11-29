#pragma once

#include "CodeArena.h"

#ifdef __cplusplus
extern "C" {
#endif

enum { FH_HELLO_ARENA_SIZE = 256 * 1024 };

// Renvoie le statut invité (0–255), ou -1 si l'hôte a refusé l'exécution.
int fh_run_hello(FHCodeArena *arena, const void *elf, size_t length, char *output, size_t capacity);

#ifdef __cplusplus
}
#endif
