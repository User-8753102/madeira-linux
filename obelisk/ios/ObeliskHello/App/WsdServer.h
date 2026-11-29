// wsd-ios : serveur du protocole wsd v1 (voile-lkd wsd/PROTOCOL.md) dans le processus de l'app.
// Le pilote Wine wineobelisk.so (invité x86-64 sous FEX) s'y connecte par /run/obelisk/wsd.sock,
// comme au wsd Cocoa de macOS. Les fenêtres Wine sont composées dans un bureau virtuel affiché
// par un CAMetalLayer ; le toucher devient la souris de la fenêtre touchée.
#pragma once
#include <stdint.h>

#ifdef __OBJC__
#import <QuartzCore/CAMetalLayer.h>

#endif

#ifdef __cplusplus
extern "C" {
#endif

// Démarre le serveur : socket <dir>/wsd.sock (dir court, à cause de sun_path). Taille du bureau en
// pixels. Renvoie 0, ou -errno. Une seule fois par processus.
int wsd_ios_start(const char *dir, int desktop_width, int desktop_height);

// Toucher, en pixels du bureau (GameSurfaceLayout.map) : bouton gauche.
void wsd_ios_touch(int phase, double x, double y); // 0 début, 1 déplacement, 2 fin
void wsd_ios_right_click(double x, double y);
void wsd_ios_scroll(int phase, double x, double y, double dx, double dy);
void wsd_ios_key(uint32_t code, int down, uint32_t modifiers);
void wsd_ios_release_keys(void);
void wsd_ios_type(uint32_t code, int shift, const char *text);

// Compteurs pour le journal : fenêtres créées, images présentées, tampons attachés.
void wsd_ios_stats(unsigned *windows, unsigned *presents, unsigned *buffers);
// Plus long intervalle entre deux images affichées depuis l'appel précédent, en ns (remis à zéro).
uint64_t wsd_ios_take_max_frame_ns(void);

// API attendue par GuestDisplay.swift (repris de Madeira).
void winios_display_mode_changed(int w, int h);
void winios_screen_size(int *w, int *h);

#ifdef __cplusplus
}
#endif

#ifdef __OBJC__
// Le layer du bureau, à placer dans la vue plein écran.
CAMetalLayer *wsd_ios_layer(void);
#endif

#ifdef __cplusplus
extern "C" {
#endif
uint64_t wsd_ios_shown_frame_count(void);
// Confirmed new 3D overlay frames, excluding GDI/launcher windows.
uint64_t wsd_ios_rendered_frame_count(void);
unsigned wsd_ios_copy_frame_times(double *, unsigned, unsigned, double *);
#ifdef __cplusplus
}
#endif

#ifdef __cplusplus
extern "C" {
#endif
void wsd_ios_pointer(double, double, uint32_t, uint32_t);
#ifdef __cplusplus
}
#endif
