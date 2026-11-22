#include "ObeliskCore.h"
#include "Engine.h"
#include <errno.h>
#include <cstring>
#include <libkern/OSCacheControl.h>

uint32_t md_obelisk_abi_version(void) { return 2; }

const char *md_obelisk_arena_open(void *rx, size_t size, char *details, size_t capacity) {
    if (!rx || !size || !details || !capacity) return "Invalid JIT arena arguments";
    return obh_arena_open(rx, size, details, capacity);
}

size_t md_obelisk_arena_used(void) { return obh_arena_used(); }

int md_obelisk_jit_probe(void *rx, void *rw) {
    if (!rx || !rw) return -EINVAL;
    // Before FEX allocates code: mov w0, #42; ret. The engine may overwrite
    // these bytes once the probe has returned and the guest starts.
    const uint32_t code[] = {0x52800540, 0xd65f03c0};
    std::memcpy(rw, code, sizeof code);
    sys_dcache_flush(rw, sizeof code);
    sys_icache_invalidate(rx, sizeof code);
    return reinterpret_cast<int (*)()>(rx)();
}

int md_obelisk_run(const char *rootfs, const char *log_path,
                   const char *const *argv, int swap_mb,
                   md_obelisk_done_fn done, void *context) {
    if (!rootfs || !*rootfs || !log_path || !*log_path ||
        !argv || !argv[0] || !*argv[0] || swap_mb < 0 || !done) return -EINVAL;
    return obh_run(rootfs, log_path, argv, swap_mb, done, context);
}
