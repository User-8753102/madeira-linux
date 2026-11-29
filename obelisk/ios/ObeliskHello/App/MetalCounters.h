#pragma once
#include <stdint.h>
#ifdef __cplusplus
extern "C" {
#endif
// Compteurs de compilation Metal (bibliothèques et pipelines créés), pour le journal à 1 Hz.
void obh_metal_counters_install(void);
void obh_metal_counters(uint64_t *libraries, uint64_t *pipelines);
#ifdef __cplusplus
}
#endif
