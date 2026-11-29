// Banc macOS d'ObeliskHello : même Engine.cpp que l'app, avec une région RX + alias RW
// créés ici (sur iPhone, StikDebug prépare la région). Sert à reproduire les essais hors iPhone.
#include "Engine.h"
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>
#ifdef OBH_WITH_NEPTUNE
#include "GamepadInput.h"
#include "NeptuneServer.h"
#include "WsdServer.h"
extern "C" void obh_mac_desktop(void);
#endif

static void done(void *, int status) {
  fprintf(stdout, "statut %d\n", status);
  fflush(stdout);
  _exit(status);
}

int main(int argc, char **argv) {
  if (argc < 4) { fprintf(stderr, "usage: hello-mac ROOTFS LOG SWAP_MB ELF [args...]\n"); return 2; }
  size_t size = static_cast<size_t>(OBH_ARENA_SIZE);
  // Banc : OBH_MAC_ARENA_MB et OBH_MAC_CODE_CAP_MB reproduisent une arène presque pleine.
  if (const char *m = getenv("OBH_MAC_ARENA_MB")) size = static_cast<size_t>(atoi(m)) << 20;
  if (const char *c = getenv("OBH_MAC_CODE_CAP_MB")) obh_set_code_cache_max(static_cast<size_t>(atoi(c)) << 20);
  mach_vm_address_t rx = 0;
  if (mach_vm_allocate(mach_task_self(), &rx, size, VM_FLAGS_ANYWHERE) != KERN_SUCCESS ||
      mach_vm_protect(mach_task_self(), rx, size, FALSE, VM_PROT_READ | VM_PROT_EXECUTE) != KERN_SUCCESS) {
    fprintf(stderr, "région RX refusée\n");
    return 1;
  }
  char details[256] = {};
  if (const char *e = obh_arena_open(reinterpret_cast<void *>(rx), size, details, sizeof details)) {
    fprintf(stderr, "%s %s\n", e, details);
    return 1;
  }
#ifdef OBH_WITH_NEPTUNE
  const char *socket_dir = getenv("OBH_WSD");
  const char *dxmt = getenv("OBH_DXMT");
  if (!socket_dir || !dxmt || wsd_ios_start(socket_dir, 1280, 720) ||
      obh_neptune_start(socket_dir, dxmt)) {
    fprintf(stderr, "démarrage de wsd-ios ou Neptune refusé\n");
    return 3;
  }
  if (const int input = obh_input_start(socket_dir)) {
    fprintf(stderr, "démarrage d’input-ios refusé (%d)\n", input);
    return 3;
  }
#endif
  int rc = obh_run(argv[1], argv[2], const_cast<const char *const *>(argv + 4), atoi(argv[3]), done, nullptr);
  if (rc) { fprintf(stderr, "obh_run %d\n", rc); return 1; }
#ifdef OBH_WITH_NEPTUNE
  obh_mac_desktop();
#else
  for (;;) pause();
#endif
}
