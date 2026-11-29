#pragma once
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

// Appelé sur le fil principal avant le démarrage de Wine.
int obh_input_start(const char *directory);
/* Main thread, before start: disable independent GCController collection. */
int obh_input_use_host_state(void);
/* Any thread: publish Madeira's already merged XInput snapshot, slots 0..3. */
void obh_input_set_host_state(int slot, int connected, uint16_t buttons, uint8_t lt, uint8_t rt,
                              int16_t lx, int16_t ly, int16_t rx, int16_t ry);

#ifdef __cplusplus
}
#endif
