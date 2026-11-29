/* window.c: the host window that holds guest memory. Owner: mm.
 *
 * Production (lkd_config.guest_window_base != 0): one PROT_NONE, MAP_NORESERVE reservation of
 * guest_window_bytes (default 2^46) at the configured base, else at the first free candidate of the
 * measured free map (reports/fexcore-darwin-port.md: free 0x7d80000000..0x7ffffe000000, a 2^46
 * reservation succeeds, 2^47 fails; the prototype engine ran with a base of 8 TiB), else anywhere.
 * The reservation is tested with mach_vm_allocate(VM_FLAGS_FIXED), which fails instead of replacing an
 * existing mapping, then turned into a uniform mmap reservation.
 */
#include <errno.h>
#include <mach/mach.h>
#include <mach/mach_vm.h>
#include <sys/mman.h>
#include <unistd.h>

#include "mm_priv.h"
#ifdef LKD_MONO_PROCESS
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <sys/stat.h>
#include "guest_slots.h"
#endif

uint64_t mm_hps = 16384;
#ifdef LKD_MONO_PROCESS
/* ADR-0009: one host reserve for every slot-mode address space of the process (created on first use). */
static gs_pool *slot_pool;
static pthread_mutex_t slot_pool_lock = PTHREAD_MUTEX_INITIALIZER;

/* Offsets are relative to the host reserve. A page belongs to only one slot owner at a time.
 * The VMA locks serialize transitions within an owner, the swap lock serializes accounting
 * across owners. The backing and bitmap, once installed, live as long as the reserve. */
static struct {
    pthread_mutex_t lock;
    int fd;
    uint64_t limit, minimum, used;
    uint8_t *bits, *ram_bits;
    uint64_t ram_limit, ram_used;
    int disabled;
} slot_swap = { .lock = PTHREAD_MUTEX_INITIALIZER, .fd = -1 };

static uint64_t swap_mib(const char *name, uint64_t fallback)
{
    const char *value = getenv(name);
    if (!value || *value < '0' || *value > '9') return fallback;
    char *end;
    unsigned long long mib = strtoull(value, &end, 10);
    return !*end && mib <= (UINT64_MAX >> 20) ? (uint64_t)mib << 20 : fallback;
}

static void slot_swap_init(void)
{
    uint64_t limit = swap_mib("LKD_SWAP_MB", 0);
    if (!limit) return;
    uint64_t size = gs_pool_slots(slot_pool) << gs_pool_shift(slot_pool);
    const char *tmp = getenv("TMPDIR");
    if (!tmp || !*tmp) tmp = "/tmp";
    char name[PATH_MAX];
    int n = snprintf(name, sizeof name, "%s/obelisk-swap.XXXXXX", tmp);
    if (n < 0 || (size_t)n >= sizeof name) {
        lkd_log("mm: slots: swap disabled: temporary path too long");
        return;
    }
    int fd = mkstemp(name);
    if (fd < 0) {
        lkd_log("mm: slots: swap disabled: cannot create backing (%d)", errno);
        return;
    }
    struct fpunchhole probe = { .fp_length = (off_t)mm_hps };
    if (unlink(name) || fcntl(fd, F_SETFD, FD_CLOEXEC) || ftruncate(fd, (off_t)size) ||
        fcntl(fd, F_PUNCHHOLE, &probe)) {
        lkd_log("mm: slots: swap disabled: cannot prepare backing (%d)", errno);
        close(fd);
        return;
    }
    uint8_t *bits = calloc((size / mm_hps + 7) / 8, 1);
    if (!bits) {
        lkd_log("mm: slots: swap disabled: cannot allocate bitmap");
        close(fd);
        return;
    }
    slot_swap.fd = fd;
    slot_swap.limit = limit < size ? limit : size;
    slot_swap.minimum = swap_mib("LKD_SWAP_MIN_MB", 8ull << 20);
    slot_swap.bits = bits;
    uint64_t ram_limit = swap_mib("LKD_RAM_BUDGET_MB", 0);
    if (ram_limit) {
        slot_swap.ram_bits = calloc((size / mm_hps + 7) / 8, 1);
        if (slot_swap.ram_bits) {
            slot_swap.ram_limit = ram_limit < size ? ram_limit : size;
            lkd_log("mm: slots: RAM budget active: %llu MiB",
                    (unsigned long long)(slot_swap.ram_limit >> 20));
        } else {
            lkd_log("mm: slots: RAM budget unavailable: cannot allocate bitmap");
        }
    }
    lkd_log("mm: slots: swap active: %llu MiB, minimum %llu MiB",
            (unsigned long long)(slot_swap.limit >> 20), (unsigned long long)(slot_swap.minimum >> 20));
}

static uint64_t swap_offset(uint64_t host) { return host - gs_pool_base(slot_pool); }

static unsigned swap_marked(uint64_t offset)
{
    uint64_t p = offset / mm_hps;
    return (slot_swap.bits[p / 8] >> (p % 8)) & 1u;
}

static void swap_mark(uint64_t offset, uint64_t len, int marked)
{
    for (uint64_t p = offset / mm_hps, end = (offset + len) / mm_hps; p < end; ++p) {
        if (marked) slot_swap.bits[p / 8] |= 1u << (p % 8);
        else slot_swap.bits[p / 8] &= ~(1u << (p % 8));
    }
    if (marked) slot_swap.used += len;
    else slot_swap.used -= len;
}

static uint64_t swap_run(uint64_t offset, uint64_t len, unsigned marked)
{
    uint64_t n = mm_hps;
    while (n < len && swap_marked(offset + n) == marked) n += mm_hps;
    return n;
}

/* Called after removal/replacement of the guest projection, or before destroying its owner.
 * If storage reclamation fails, disable fresh projections to prevent stale bytes reappearing. */
static int empty_range(uint64_t host, uint64_t size);

static void swap_punch(uint64_t offset, uint64_t len)
{
    struct fpunchhole hole = { .fp_offset = (off_t)offset, .fp_length = (off_t)len };
    if (fcntl(slot_swap.fd, F_PUNCHHOLE, &hole) < 0 && !slot_swap.disabled) {
        slot_swap.disabled = 1;
        lkd_log("mm: slots: swap disabled: hole punch failed (%d)", errno);
    }
}

static void swap_drop_range(uint64_t host, uint64_t len, int remove_mapping)
{
    if (slot_swap.fd < 0) return;
    uint64_t offset = swap_offset(host);
    pthread_mutex_lock(&slot_swap.lock);
    if (slot_swap.ram_used) {
        for (uint64_t page = offset / mm_hps, end = (offset + len) / mm_hps; page < end; ++page) {
            unsigned mask = 1u << (page % 8);
            if (slot_swap.ram_bits[page / 8] & mask) {
                slot_swap.ram_bits[page / 8] &= ~mask;
                slot_swap.ram_used -= mm_hps;
            }
        }
    }
    uint64_t before = slot_swap.used;
    for (uint64_t p = 0, n; p < len; p += n) {
        unsigned marked = swap_marked(offset + p);
        n = swap_run(offset + p, len - p, marked);
        if (!marked) continue;
        if (remove_mapping && empty_range(host + p, n) != 0) abort();
        swap_punch(offset + p, n);
        swap_mark(offset + p, n, 0);
    }
    /* APFS may reserve blocks just beyond the pages written, including slot gaps.
     * Reclaim those extents too when no domain uses the backing. */
    if (before && !slot_swap.used) swap_punch(0, gs_pool_slots(slot_pool) << gs_pool_shift(slot_pool));
    pthread_mutex_unlock(&slot_swap.lock);
}

static void swap_drop(uint64_t host, uint64_t len) { swap_drop_range(host, len, 0); }

/* Map a prefix of a fresh range. A full budget or an mmap failure falls back to anonymous. */
static uint64_t swap_map(uint64_t host, uint64_t len, int prot)
{
    if (slot_swap.fd < 0) return 0;
    uint64_t offset = swap_offset(host);
    pthread_mutex_lock(&slot_swap.lock);
    uint64_t avail = slot_swap.limit - slot_swap.used;
    uint64_t n = len < avail ? len : avail;
    if (slot_swap.disabled || !n ||
        mmap((void *)(uintptr_t)host, n, prot, MAP_SHARED | MAP_FIXED, slot_swap.fd, (off_t)offset) == MAP_FAILED) {
        n = 0;
    } else {
        swap_mark(offset, n, 1);
    }
    pthread_mutex_unlock(&slot_swap.lock);
    return n;
}

/* Use ordinary RAM for a prefix of a fresh swap-eligible range. Only count
 * successful mappings. Their charges are released with the host range. */
static uint64_t swap_map_ram(uint64_t host, uint64_t len, int prot)
{
    if (!slot_swap.ram_limit) return 0;
    pthread_mutex_lock(&slot_swap.lock);
    uint64_t available = slot_swap.ram_limit > slot_swap.ram_used ? slot_swap.ram_limit - slot_swap.ram_used : 0;
    uint64_t n = len < available ? len : available;
    if (n && mmap((void *)(uintptr_t)host, n, prot,
                  MAP_FIXED | MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0) != MAP_FAILED) {
        uint64_t first = swap_offset(host) / mm_hps;
        for (uint64_t page = first; page < first + n / mm_hps; ++page)
            slot_swap.ram_bits[page / 8] |= 1u << (page % 8);
        slot_swap.ram_used += n;
    } else {
        n = 0;
    }
    pthread_mutex_unlock(&slot_swap.lock);
    return n;
}

static int swap_copy(uint64_t dst, uint64_t src, uint64_t len, int prot, int file)
{
    /* A read-only alias also handles inaccessible or watched source pages without opening
     * them to guest threads. Acquire it before replacing the destination mapping. */
    void *input = mmap(NULL, len, PROT_READ, MAP_SHARED, slot_swap.fd, (off_t)swap_offset(src));
    if (input == MAP_FAILED) return (int)LKD_HOST_ERR();
    uint64_t backed = file ? swap_map(dst, len, PROT_READ | PROT_WRITE) : 0;
    void *tail = (void *)(uintptr_t)(dst + backed);
    if (backed < len &&
        mmap(tail, len - backed, PROT_READ | PROT_WRITE, MAP_FIXED | MAP_PRIVATE | MAP_ANON, -1, 0) == MAP_FAILED) {
        int err = (int)LKD_HOST_ERR();
        munmap(input, len);
        return err;
    }
    memcpy((void *)(uintptr_t)dst, input, len);
    munmap(input, len);
    if (dst == src) swap_drop(dst, len);
    return mprotect((void *)(uintptr_t)dst, len, prot) < 0 ? (int)LKD_HOST_ERR() : 0;
}

int mm_swap_enabled(void) { return slot_swap.fd >= 0; }

int mm_swap_candidate(const mm_vma *v)
{
    return mm_swap_enabled() && !v->bk && !(v->vflags & (VF_SHARED | VF_HOSTSHARED | VF_STACK_HINT)) &&
           !(v->prot & LX_PROT_EXEC) && v->lkind != LBL_STACK && v->lkind != LBL_SPECIAL &&
           v->end - v->start >= slot_swap.minimum;
}

int mm_swap_page(uint64_t guest)
{
    if (slot_swap.fd < 0 || !mm_win.slots) return 0;
    uint64_t host = (uint64_t)(uintptr_t)mm_h(guest);
    if (!host) return 0;
    pthread_mutex_lock(&slot_swap.lock);
    int marked = swap_marked(swap_offset(host));
    pthread_mutex_unlock(&slot_swap.lock);
    return marked;
}

int mm_swap_stat(uint64_t *disk)
{
    if (slot_swap.fd < 0) return -1;
    struct stat st;
    if (fstat(slot_swap.fd, &st)) return -1;
    *disk = (uint64_t)st.st_blocks * 512;
    return 0;
}

static struct mm_window first_window;
static _Thread_local struct mm_window *selected_window;
struct mm_window *mm_mono_window(void) { return selected_window ? selected_window : &first_window; }
void mm_mono_select(struct mm_window *w)
{
    if (!w) w = &first_window;
    selected_window = w;
    if (w->slots) {
        /* ADR-0009: no linear base; lkd_g2h reads the slot table. */
        lkd_guest_base = 0;
        lkd_guest_size = 0;
        lkd_guest_slot_table = gs_space_table(w->slots);
        lkd_guest_slot_shift = gs_pool_shift(slot_pool);
        return;
    }
    lkd_guest_slot_table = NULL;
    lkd_guest_base = w->identity ? 0 : w->host_lo;
    lkd_guest_size = w->identity ? 0 : w->size;
}
void *lkd_mono_hold_mm(lkd_task *t) { return lkd_mm_get(mm_of(t)); }
void lkd_mono_drop_mm(void *mm) { lkd_mm_put(mm); }
void lkd_mono_activate_task(lkd_task *t)
{
    if (t && t->mm && t->mm->window) mm_mono_select(t->mm->window);
}
#else
struct mm_window mm_win;
#endif

#define MACOS_USER_TOP 0x7ffffe000000ull /* measured, reports/fexcore-darwin-port.md */

/* "Empty" host range: no access and maximum protection none. XNU splits an anonymous mapping whose maximum protection is
 * not none into entries of ANON_CHUNK_SIZE (128 MiB): MESURE, a 2^46 PROT_NONE MAP_NORESERVE reservation is 524288
 * kernel VM map entries, the same range mapped with maximum protection none is 1. The kernel zone of map entries is
 * global; 332 runtime processes with such a window exhausted it and panicked the Mac (2026-10-02 20:21). Such a range
 * holds no data, so mm_host_protect re-creates it as fresh anonymous memory before giving it any access. */
static int empty_range(uint64_t host, uint64_t size)
{
    mach_vm_address_t a = host;
    kern_return_t k = mach_vm_map(mach_task_self(), &a, size, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE, MEMORY_OBJECT_NULL,
                                  0, FALSE, VM_PROT_NONE, VM_PROT_NONE, VM_INHERIT_COPY);
    return k == KERN_SUCCESS ? 0 : -LX_ENOMEM;
}

static int try_fixed(uint64_t base, uint64_t size)
{
    if (base & (mm_hps - 1)) return -1;
    if (base + size < base || base + size > MACOS_USER_TOP) return -1;
    mach_vm_address_t a = base;
    if (mach_vm_allocate(mach_task_self(), &a, size, VM_FLAGS_FIXED) != KERN_SUCCESS) return -1;
    if (empty_range(base, size) != 0) {
        mach_vm_deallocate(mach_task_self(), base, size);
        return -1;
    }
    return 0;
}

#ifdef LKD_MONO_PROCESS
/* Slot-mode address space: a table in the shared reserve instead of a linear window. Guest addresses are
 * [0, 2^47 - one host page), like Linux x86-64 user space; nothing has a host address yet. */
static int slot_window_reserve(const lkd_config *c)
{
    pthread_mutex_lock(&slot_pool_lock);
    int e = 0;
    if (!slot_pool) {
        e = gs_pool_create_ex(c->guest_slot_pool_bytes, c->guest_slot_shift ? c->guest_slot_shift : GS_SHIFT_DEFAULT, &slot_pool);
        if (!e) slot_swap_init();
    }
    pthread_mutex_unlock(&slot_pool_lock);
    if (e) {
        lkd_log("mm: cannot reserve the slot pool of %llu bytes (shift %u): %d", (unsigned long long)c->guest_slot_pool_bytes,
                c->guest_slot_shift, e);
        return -LX_ENOMEM;
    }
    gs_space *sp;
    if (gs_space_create(slot_pool, &sp)) {
        lkd_log("mm: slots: cannot create an address space (table of %llu bytes)", (unsigned long long)gs_space_bytes(slot_pool));
        return -LX_ENOMEM;
    }
    mm_win.slots = sp;
    mm_win.host_lo = 0;
    mm_win.size = 1ull << GS_GUEST_BITS;
    mm_win.identity = 0;
    mm_win.g_lo = 0;
    mm_win.g_hi = (1ull << GS_GUEST_BITS) - mm_hps;
    mm_win.min_addr = 0x10000; /* vm.mmap_min_addr = 65536 (Debian default) */
    mm_win.reserved = 1;
    mm_mono_select(&mm_win);
    return mm_watch_init();
}

void mm_mono_slots_free(struct mm_window *w)
{
    if (w->slots) {
        if (slot_swap.fd >= 0) {
            const int64_t *rev = gs_space_rev(w->slots);
            uint64_t size = 1ull << gs_pool_shift(slot_pool);
            for (uint64_t i = 0; i < gs_pool_slots(slot_pool); ++i)
                if (rev[i]) swap_drop_range(gs_pool_base(slot_pool) + i * size, size, 1);
        }
        gs_space_destroy(w->slots);
    }
    w->slots = NULL;
}

uint64_t lkd_mono_slot_h2g(uint64_t hva)
{
    struct mm_window *w = mm_mono_window();
    gs_space *sp;
    uint64_t g;
    if (!w->slots || gs_h2g(slot_pool, hva, &sp, &g) || sp != w->slots) return ~0ull;
    return g;
}

int lkd_mono_slot_config(uint64_t *table, uint64_t *pool_base, unsigned *shift, unsigned *rev_bits)
{
    struct mm_window *w = mm_mono_window();
    if (!w->slots) return -1;
    *table = (uint64_t)(uintptr_t)gs_space_table(w->slots);
    *pool_base = gs_pool_base(slot_pool);
    *shift = gs_pool_shift(slot_pool);
    *rev_bits = gs_pool_rev_bits(slot_pool);
    return 0;
}

int mm_slot_mode(void) { return mm_win.slots != NULL; }

void mm_slot_log_usage(const char *why)
{
    if (!slot_pool) return;
    lkd_log("mm: slots: %s: %llu active of %llu (slot %u MiB)", why, (unsigned long long)gs_pool_active(slot_pool),
            (unsigned long long)gs_pool_slots(slot_pool), 1u << (gs_pool_shift(slot_pool) - 20));
}

uint64_t mm_run(uint64_t g, uint64_t len)
{
    if (!mm_win.slots || !len) return len;
    if (g >> GS_GUEST_BITS) return len; /* no host anywhere above: one run without host */
    if (lkd_g2h(g)) return gs_contig(mm_win.slots, g, len);
    /* Run without host: up to the next slot that has one. Found from the reserve's slots (a few hundred),
     * never by reading the table: a scan of 2^21 entries took milliseconds and committed table pages,
     * and every teardown walks the whole 2^47 space. */
    uint64_t end = gs_next_hosted(mm_win.slots, g);
    return end - g < len ? end - g : len;
}

int mm_host_ensure(uint64_t g, uint64_t len)
{
    if (!mm_win.slots || !len) return 0;
    int e = gs_map(mm_win.slots, g, len);
    if (e) {
        lkd_log("mm: slots: no host for guest 0x%llx+0x%llx (%d)", (unsigned long long)g, (unsigned long long)len, e);
        mm_slot_log_usage("refused");
    }
    return e ? -LX_ENOMEM : 0;
}

uint64_t mm_watch_index(uint64_t g)
{
    if (!mm_win.slots) return (g - mm_win.g_lo) / mm_hps;
    uint64_t h = (uint64_t)(uintptr_t)lkd_g2h(g);
    return h ? (h - gs_pool_base(slot_pool)) / mm_hps : UINT64_MAX;
}

uint64_t mm_watch_pages(void)
{
    if (!mm_win.slots) return mm_win.size / mm_hps;
    return ((gs_pool_slots(slot_pool) + 1) << gs_pool_shift(slot_pool)) / mm_hps;
}
#else
int mm_slot_mode(void) { return 0; }
int mm_swap_enabled(void) { return 0; }
int mm_swap_candidate(const mm_vma *v) { (void)v; return 0; }
#endif

static int host_remap(uint64_t dst, uint64_t src, uint64_t len, int copy, int inherit)
{
    mach_vm_address_t target = dst;
    vm_prot_t cur, max;
    return mach_vm_remap(mach_task_self(), &target, len, 0, VM_FLAGS_FIXED | VM_FLAGS_OVERWRITE,
                         mach_task_self(), src, copy, &cur, &max, (vm_inherit_t)inherit) == KERN_SUCCESS
           ? 0 : -LX_ENOMEM;
}

int mm_host_clone(uint64_t dst, uint64_t src, uint64_t len, int copy, int inherit)
{
#ifdef LKD_MONO_PROCESS
    if (slot_swap.fd >= 0 && mm_win.slots) {
        for (uint64_t p = 0, n; p < len; p += n) {
            uint64_t offset = swap_offset(src + p);
            pthread_mutex_lock(&slot_swap.lock);
            unsigned marked = swap_marked(offset);
            n = swap_run(offset, len - p, marked);
            pthread_mutex_unlock(&slot_swap.lock);
            if (marked) {
                mach_vm_address_t start = src + p;
                mach_vm_size_t size = 0;
                vm_region_basic_info_data_64_t info;
                mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
                mach_port_t object = MACH_PORT_NULL;
                kern_return_t k = mach_vm_region(mach_task_self(), &start, &size, VM_REGION_BASIC_INFO_64,
                                                  (vm_region_info_t)&info, &count, &object);
                if (object != MACH_PORT_NULL) mach_port_deallocate(mach_task_self(), object);
                if (k != KERN_SUCCESS || start > src + p) return -LX_ENOMEM;
                uint64_t region = start + size - (src + p);
                if (region < n) n = region;
                swap_drop(dst + p, n);
                int e = swap_copy(dst + p, src + p, n, info.protection, 1);
                if (e) return e;
            } else {
                int e = host_remap(dst + p, src + p, n, copy, inherit);
                if (e) return e;
                swap_drop(dst + p, n);
            }
        }
        return 0;
    }
#endif
    return host_remap(dst, src, len, copy, inherit);
}

void mm_host_file_replaced(uint64_t host, uint64_t len)
{
#ifdef LKD_MONO_PROCESS
    if (mm_win.slots) swap_drop(host, len);
#else
    (void)host;
    (void)len;
#endif
}

/* Remap host [src_g, src_g+len) onto [dst_g, dst_g+len) (mach_vm_remap, copy = copy-on-write). Slot mode:
 * the destination gets hosts first, then each piece common to a source run and a destination run goes in
 * one call; source runs without host leave the destination empty. */
int mm_host_remap(uint64_t dst_g, uint64_t src_g, uint64_t len, int copy, int inherit)
{
    int e = mm_host_ensure(dst_g, len);
    if (e) return e;
    for (uint64_t o = 0, n; o < len; o += n) {
        n = mm_run(src_g + o, len - o);
        uint64_t m = mm_run(dst_g + o, n);
        if (m < n) n = m;
        void *src = mm_h(src_g + o);
        if (!src) continue;
        uint64_t target = (uint64_t)(uintptr_t)mm_h(dst_g + o);
        int r = mm_host_clone(target, (uint64_t)(uintptr_t)src, n, copy, inherit);
        if (r) return r;
    }
    return 0;
}

/* mmap of a host file over [g, g+len) at file offset off, run by run (hosts given first in slot mode). */
int mm_host_map_file(uint64_t g, uint64_t len, int hprot, int flags, int fd, uint64_t off)
{
    int e = mm_host_ensure(g, len);
    if (e) return e;
    MM_HOST_RUNS(a, n, h, g, len) {
        if (mmap((void *)(uintptr_t)h, n, hprot, flags | MAP_FIXED, fd, (off_t)(off + (a - g))) == MAP_FAILED)
            return (int)LKD_HOST_ERR();
        mm_host_file_replaced(h, n);
    }
    return 0;
}
#ifndef LKD_MONO_PROCESS
uint64_t mm_run(uint64_t g, uint64_t len) { (void)g; return len; }
int mm_host_ensure(uint64_t g, uint64_t len) { (void)g; (void)len; return 0; }
uint64_t mm_watch_index(uint64_t g) { return (g - mm_win.g_lo) / mm_hps; }
uint64_t mm_watch_pages(void) { return mm_win.size / mm_hps; }
#endif

int mm_window_reserve(uint64_t want, uint64_t size, int identity)
{
    if (mm_win.reserved) return 0;
#ifdef LKD_MONO_PROCESS
    {
        const lkd_config *c = lkd_config_get();
        if (!identity && c->guest_slot_pool_bytes) return slot_window_reserve(c);
    }
#endif
#ifndef LKD_MONO_PROCESS
    mm_hps = (uint64_t)getpagesize();
#endif
    size = HP_UP(size);
    if (size < 64 * mm_hps) return -LX_EINVAL;
    uint64_t base = 0;
    if (identity) {
        void *p = mmap(NULL, size, PROT_NONE, MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
        if (p == MAP_FAILED) return LKD_HOST_ERR();
        base = (uint64_t)(uintptr_t)p;
    } else {
        static const uint64_t cand[] = { 0, 0x80000000000ull /* 8 TiB */, 0x100000000000ull, 0x200000000000ull,
                                         0x7d80000000ull };
        int ok = 0;
        for (unsigned i = 0; i < sizeof cand / sizeof cand[0] && !ok; i++) {
            uint64_t b = i == 0 ? want : cand[i];
            if (b && try_fixed(b, size) == 0) { base = b; ok = 1; }
        }
        if (!ok && want) {
            /* Diagnostic: what occupies the wanted range (a host mapping placed there before the reservation). */
            mach_vm_address_t r = want;
            for (int n = 0; n < 8; n++) {
                mach_vm_size_t rs = 0; vm_region_basic_info_data_64_t inf; mach_msg_type_number_t c = VM_REGION_BASIC_INFO_COUNT_64; mach_port_t o;
                if (mach_vm_region(mach_task_self(), &r, &rs, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&inf, &c, &o) != KERN_SUCCESS || r >= want + size) break;
                lkd_log("mm: wanted guest window range is occupied at 0x%llx size 0x%llx prot %d", (unsigned long long)r, (unsigned long long)rs, inf.protection);
                r += rs;
            }
        }
        if (!ok) {
            mach_vm_address_t a = 0;
            /* anywhere, 1 GiB aligned */
            if (mach_vm_map(mach_task_self(), &a, size, (1ull << 30) - 1, VM_FLAGS_ANYWHERE, MEMORY_OBJECT_NULL, 0,
                            FALSE, VM_PROT_NONE, VM_PROT_ALL, VM_INHERIT_COPY) != KERN_SUCCESS)
                return -LX_ENOMEM;
            if (empty_range(a, size) != 0) {
                mach_vm_deallocate(mach_task_self(), a, size);
                return -LX_ENOMEM;
            }
            base = a;
        }
        if (want && base != want) lkd_log("mm: guest window wanted at 0x%llx, placed at 0x%llx",
                                          (unsigned long long)want, (unsigned long long)base);
    }
    mm_win.host_lo = base;
    mm_win.size = size;
    mm_win.identity = identity;
    lkd_guest_base = identity ? 0 : base;
    lkd_guest_size = identity ? 0 : size;
    mm_win.g_lo = identity ? base : 0;
    mm_win.g_hi = mm_win.g_lo + size;
    mm_win.min_addr = mm_win.g_lo + 0x10000; /* vm.mmap_min_addr = 65536 (Debian default) */
    mm_win.reserved = 1;
    return mm_watch_init();
}

void *mm_h(uint64_t g) { return lkd_g2h(g); }

int mm_host_reset(uint64_t g, uint64_t len)
{
    if (!len) return 0;
    if (mm_slot_mode()) {
        /* Runs with a host become empty again; runs without one have nothing to reset. The slots keep their
         * host (released with the address space). */
        for (uint64_t a = g, n; a < g + len; a += n) {
            n = mm_run(a, g + len - a);
            void *h = mm_h(a);
            if (h) {
                int e = empty_range((uint64_t)(uintptr_t)h, n);
                if (e) return e;
#ifdef LKD_MONO_PROCESS
                swap_drop((uint64_t)(uintptr_t)h, n);
#endif
            }
        }
        return 0;
    }
    if (mm_win.identity) {
        /* Test mode (identity window inside an ordinary host mapping): keep the plain mapping. */
        void *p = mmap(mm_h(g), len, PROT_NONE, MAP_FIXED | MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
        return p == MAP_FAILED ? (int)LKD_HOST_ERR() : 0;
    }
    return empty_range((uint64_t)(uintptr_t)mm_h(g), len);
}

/* Give access to [g, g+len). Parts that are still "empty" (maximum protection none, see empty_range) become fresh
 * anonymous zero memory first; parts that hold data are only mprotect'ed. Walked region by region so that a range mixing
 * both never loses data. */
static int host_protect(uint64_t host, uint64_t len, int hprot, enum mm_swap_mode swap);

int mm_host_protect_mode(uint64_t g, uint64_t len, int hprot, enum mm_swap_mode swap)
{
    if (!len) return 0;
    if (!mm_slot_mode()) return host_protect((uint64_t)(uintptr_t)mm_h(g), len, hprot, MM_SWAP_KEEP);
    /* Slot mode: any access needs a host (ADR-0009: PROT_NONE ranges take no slot). */
    if (hprot != PROT_NONE) {
        int e = mm_host_ensure(g, len);
        if (e) return e;
    }
    for (uint64_t a = g, n; a < g + len; a += n) {
        n = mm_run(a, g + len - a);
        void *h = mm_h(a);
        if (!h) continue; /* PROT_NONE on a range without host: nothing to do */
        int e = host_protect((uint64_t)(uintptr_t)h, n, hprot, swap);
        if (e) return e;
    }
    return 0;
}

int mm_host_protect(uint64_t g, uint64_t len, int hprot)
{
    return mm_host_protect_mode(g, len, hprot, MM_SWAP_KEEP);
}

static int host_protect(uint64_t host, uint64_t len, int hprot, enum mm_swap_mode swap)
{
#ifndef LKD_MONO_PROCESS
    (void)swap;
#else
    if (swap == MM_SWAP_ANON && slot_swap.fd >= 0) {
        for (uint64_t p = 0, n; p < len; p += n) {
            uint64_t offset = swap_offset(host + p);
            pthread_mutex_lock(&slot_swap.lock);
            unsigned marked = swap_marked(offset);
            n = swap_run(offset, len - p, marked);
            pthread_mutex_unlock(&slot_swap.lock);
            if (!marked) continue;
            int e = swap_copy(host + p, host + p, n, hprot, 0);
            if (e) return e;
        }
    }
#endif
    if (mprotect((void *)(uintptr_t)host, len, hprot) == 0) return 0;
    if (errno != EACCES && errno != ENOTSUP) return (int)LKD_HOST_ERR();
    uint64_t a = host, end = a + len;
    while (a < end) {
        mach_vm_address_t ra = a;
        mach_vm_size_t rs = 0;
        vm_region_basic_info_data_64_t info;
        mach_msg_type_number_t cnt = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t obj;
        if (mach_vm_region(mach_task_self(), &ra, &rs, VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &cnt, &obj) != KERN_SUCCESS)
            return -LX_ENOMEM;
        if (ra > a) return -LX_ENOMEM; /* a hole inside the window: never expected */
        uint64_t re = ra + rs < end ? ra + rs : end;
        if (info.max_protection == VM_PROT_NONE) {
#ifdef LKD_MONO_PROCESS
            if (swap == MM_SWAP_ALLOW && hprot != PROT_NONE) {
                a += swap_map_ram(a, re - a, hprot);
                if (a < re) a += swap_map(a, re - a, hprot);
            }
            if (a == re) continue;
#endif
            void *p = mmap((void *)(uintptr_t)a, re - a, hprot, MAP_FIXED | MAP_PRIVATE | MAP_ANON | MAP_NORESERVE, -1, 0);
            if (p == MAP_FAILED) return (int)LKD_HOST_ERR();
        } else if (mprotect((void *)(uintptr_t)a, re - a, hprot) < 0) {
            return (int)LKD_HOST_ERR();
        }
        a = re;
    }
    return 0;
}

/* x86 page tables cannot express write-only or execute-only: any access right implies read. */
int mm_host_prot_of(uint32_t p)
{
    int h = 0;
    if (p & (LX_PROT_READ | LX_PROT_WRITE | LX_PROT_EXEC)) h |= PROT_READ;
    if (p & LX_PROT_WRITE) h |= PROT_WRITE;
    return h;
}

/* 15 nov. 2026 : abaisser (ou relever) le budget RAM en cours de route, par exemple une fois le chargement terminé.
 * Les plages déjà en RAM y restent ; seules les nouvelles allocations éligibles vont au fichier swap.
 * Sans budget initial (LKD_RAM_BUDGET_MB absent), sans effet. */
void lkd_set_ram_budget_mb(uint64_t mib)
{
    pthread_mutex_lock(&slot_swap.lock);
    int active = slot_swap.ram_bits != NULL;
    if (active) slot_swap.ram_limit = mib << 20;
    uint64_t used = slot_swap.ram_used;
    pthread_mutex_unlock(&slot_swap.lock);
    if (active) lkd_log("mm: slots: RAM budget now %llu MiB (%llu MiB in RAM)", (unsigned long long)mib,
                        (unsigned long long)(used >> 20));
}
