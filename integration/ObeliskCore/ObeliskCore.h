#pragma once
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif

/* Experimental diagnostic ABI with basic WSD display/input. Game/store handoffs
 * and full telemetry are not connected. One backend per app process lifetime. */
#define MD_OBELISK_API __attribute__((visibility("default")))
MD_OBELISK_API uint32_t md_obelisk_abi_version(void);
MD_OBELISK_API const char *md_obelisk_arena_open(void *rx, size_t size, char *details, size_t capacity);
MD_OBELISK_API size_t md_obelisk_arena_used(void);
MD_OBELISK_API int md_obelisk_jit_probe(void *rx, void *rw);
typedef void (*md_obelisk_done_fn)(void *context, int status);
MD_OBELISK_API int md_obelisk_run(const char *rootfs, const char *log_path,
                   const char *const *argv, int swap_mb,
                   md_obelisk_done_fn done, void *context);

/* Display and input calls belong on the main thread. The returned layer is
 * borrowed and stays owned by the server until process exit. */
MD_OBELISK_API int md_obelisk_display_start(const char *directory, int width, int height);
MD_OBELISK_API void *md_obelisk_display_layer(void);
MD_OBELISK_API void md_obelisk_display_touch(int phase, double x, double y);
MD_OBELISK_API void md_obelisk_display_right_click(double x, double y);
MD_OBELISK_API void md_obelisk_display_scroll(int phase, double x, double y, double dx, double dy);
MD_OBELISK_API void md_obelisk_display_type(uint32_t code, int shift, const char *text);
MD_OBELISK_API void md_obelisk_display_key(uint32_t code, int down, uint32_t modifiers);
MD_OBELISK_API void md_obelisk_display_release_keys(void);
/* WSD protocol counters, not visible-frame FPS. */
MD_OBELISK_API void md_obelisk_display_stats(uint32_t *windows, uint32_t *presents, uint32_t *buffers);

#ifdef __cplusplus
}
#endif
