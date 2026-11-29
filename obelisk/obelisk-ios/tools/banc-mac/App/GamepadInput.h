#pragma once

#ifdef __cplusplus
extern "C" {
#endif

// Appelé sur le fil principal avant le démarrage de Wine.
int obh_input_start(const char *directory);

#ifdef __cplusplus
}
#endif
