#pragma once

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    uintptr_t rx;
    uintptr_t rw;
    size_t size;
    size_t used;
} FHCodeArena;

typedef struct {
    void *rx;
    void *rw;
    size_t size;
} FHCodeSlice;

#ifdef __cplusplus
extern "C" {
#endif

// Appeler après préparation par le débogueur. Une réservation RX validée est consommée, même si le remappage échoue.
const char *fh_arena_open_error(FHCodeArena *arena, void *rx, size_t size,
                                char *details, size_t capacity);
bool fh_arena_allocate(FHCodeArena *arena, size_t size, size_t alignment, FHCodeSlice *slice);
void fh_slice_publish(FHCodeSlice slice);
void fh_arena_close(FHCodeArena *arena);

#ifdef __cplusplus
}
#endif
