#include "JitFootprintProbe.h"
#include "CodeArena.h"

#include <dlfcn.h>
#include <mach/mach.h>
#include <stdio.h>
#include <unistd.h>

#define MIB (1024 * 1024)

static double footprint(void) {
    task_vm_info_data_t info = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    if (task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count) != KERN_SUCCESS) return -1;
    return info.phys_footprint / (double)MIB;
}

// Échelle des entrées Mach et propriétaires adaptée de Madeira, app/Madeira/JITAllocator.c,
// révision 8b52c181, GPL-3.0-or-later. Cette mesure est isolée de l'arène de production.
static void try_no_footprint(FILE *log, const FHCodeArena *arena) {
    typedef kern_return_t (*ownership_fn)(mach_port_t, mach_port_t, int, int);
    ownership_fn ownership = (ownership_fn)dlsym(RTLD_DEFAULT, "mach_memory_entry_ownership");
    if (!ownership) {
        fputs("no-footprint: symbole indisponible\n", log);
        return;
    }

    mach_port_t task = mach_task_self();
    const struct { vm_prot_t flags; mach_port_t owner; const char *label; } variants[] = {
        {VM_PROT_READ | VM_PROT_WRITE, MACH_PORT_NULL, "plain/TASK_NULL"},
        {VM_PROT_READ | VM_PROT_WRITE, task, "plain/self"},
        {MAP_MEM_VM_SHARE | VM_PROT_READ | VM_PROT_WRITE, task, "share/self"},
        {MAP_MEM_VM_SHARE | VM_PROT_READ | VM_PROT_WRITE, MACH_PORT_NULL, "share/TASK_NULL"},
    };
    for (unsigned i = 0; i < sizeof variants / sizeof *variants; ++i) {
        memory_object_size_t bytes = arena->size;
        mach_port_t entry = MACH_PORT_NULL;
        double before = footprint();
        kern_return_t kr = mach_make_memory_entry_64(task, &bytes, arena->rw, variants[i].flags,
                                                      &entry, MACH_PORT_NULL);
        if (kr != KERN_SUCCESS || !MACH_PORT_VALID(entry) || bytes < arena->size) {
            fprintf(log, "no-footprint %s: entrée Mach=%d, couverture=%llu octets\n",
                    variants[i].label, kr, (unsigned long long)bytes);
            if (MACH_PORT_VALID(entry)) mach_port_deallocate(task, entry);
            continue;
        }
        kr = ownership(entry, variants[i].owner, VM_LEDGER_TAG_DEFAULT, VM_LEDGER_FLAG_NO_FOOTPRINT);
        mach_port_deallocate(task, entry);
        fprintf(log, "no-footprint %s: ownership Mach=%d, phys_footprint %.1f -> %.1f Mio\n",
                variants[i].label, kr, before, footprint());
        if (kr == KERN_SUCCESS) break;
    }
}

static int call_rx(uintptr_t rx) {
    return ((int (*)(void))rx)();
}

static bool run_region(FILE *log, FHCodeArena *arena, obh_rx_prepare_fn prepare, size_t bytes, const char *label) {
    double before = footprint();
    void *rx = prepare(NULL, bytes);
    double reserved = footprint();
    char details[256] = {0};
    const char *error = fh_arena_open_error(arena, rx, bytes, details, sizeof details);
    if (error) {
        fprintf(log, "jit %s: %s %s\n", label, error, details);
        return false;
    }
    double aliased = footprint();
    volatile unsigned char *pages = (volatile unsigned char *)arena->rw;
    for (size_t offset = 0; offset < bytes; offset += vm_page_size) pages[offset] = 0xa5;
    uint32_t *code = (uint32_t *)arena->rw;
    code[0] = 0x52800840; // mov w0, #0x42
    code[1] = 0xd65f03c0; // ret
    fh_slice_publish((FHCodeSlice){(void *)arena->rx, (void *)arena->rw, 2 * sizeof *code});
    int result = call_rx(arena->rx);
    fprintf(log, "jit %s: avant %.1f, RX %.1f, alias %.1f, touché %.1f Mio, exécution=%#x\n",
            label, before, reserved, aliased, footprint(), result);
    fsync(fileno(log));
    return result == 0x42;
}

int obh_probe_jit(const char *log_path, obh_rx_prepare_fn prepare) {
    FILE *log = fopen(log_path, "w");
    if (!log) return 1;
    setvbuf(log, NULL, _IONBF, 0);

    FHCodeArena whole = {0};
    bool ok = run_region(log, &whole, prepare, 256 * MIB, "256 Mio");
    if (ok) {
        try_no_footprint(log, &whole);
        int result = call_rx(whole.rx);
        fprintf(log, "jit après essai no-footprint: exécution=%#x\n", result);
        ok = result == 0x42;
    }
    fh_arena_close(&whole);
    fprintf(log, "jit après libération du bloc: %.1f Mio\n", footprint());

    FHCodeArena chunks[4] = {0};
    for (unsigned i = 0; i < 4 && ok; ++i) {
        char label[32];
        snprintf(label, sizeof label, "64 Mio, tranche %u", i + 1);
        ok = run_region(log, &chunks[i], prepare, 64 * MIB, label);
    }
    for (unsigned i = 0; i < 4; ++i) fh_arena_close(&chunks[i]);
    fprintf(log, "jit après libération des tranches: %.1f Mio, statut %d\n", footprint(), ok ? 0 : 1);
    fsync(fileno(log));
    fclose(log);
    return ok ? 0 : 1;
}
