#include "CodeArena.h"

#include <libkern/OSCacheControl.h>
#include <mach/mach.h>
#include <stdio.h>

// Mach can report several entries for a single reservation.
static bool has_protected_range(vm_address_t base, vm_size_t length,
                                vm_prot_t protection, char *details, size_t capacity) {
    vm_address_t end = base + length;
    for (vm_address_t cursor = base; cursor < end;) {
        vm_address_t address = cursor;
        vm_size_t size = 0;
        vm_region_basic_info_data_64_t info = {0};
        mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
        mach_port_t object = MACH_PORT_NULL;
        kern_return_t status = vm_region_64(mach_task_self(), &address, &size,
            VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
        if (MACH_PORT_VALID(object)) {
            mach_port_deallocate(mach_task_self(), object);
        }
        if (status != KERN_SUCCESS || address > cursor || cursor - address >= size ||
            info.protection != protection) {
            if (details && capacity) {
                snprintf(details, capacity,
                    "RX à +%zu Kio : Mach %d, région 0x%llx (%zu Kio), protection %d/%d",
                    (size_t)(cursor - base) / 1024, status, (unsigned long long)address,
                    (size_t)size / 1024, info.protection, info.max_protection);
            }
            return false;
        }
        size_t available = size - (cursor - address);
        cursor += available < end - cursor ? available : end - cursor;
    }
    return true;
}

const char *fh_arena_open_error(FHCodeArena *arena, void *rx, size_t size,
                                char *details, size_t capacity) {
    // Espace utilisateur arm64 : avec EVA ou IML, une région peut se trouver au-delà de 64 Gio (J3.1).
    const uintptr_t ceiling = UINT64_C(0x800000000000);
    uintptr_t base = (uintptr_t)rx;
    if (arena->size != 0 || base == 0 || base >= ceiling || size == 0 ||
        size > ceiling - base || base % vm_page_size != 0 || size % vm_page_size != 0) {
        return "Adresse ou taille RX invalide";
    }
    if (!has_protected_range(base, size, VM_PROT_READ | VM_PROT_EXECUTE, details, capacity)) {
        return "Taille ou protection de la région RX inattendue";
    }

    vm_address_t alias = 0;
    vm_prot_t current = 0, maximum = 0;
    if (vm_remap(mach_task_self(), &alias, size, 0, VM_FLAGS_ANYWHERE,
            mach_task_self(), base, FALSE, &current, &maximum, VM_INHERIT_NONE) != KERN_SUCCESS) {
        vm_deallocate(mach_task_self(), base, size);
        return "vm_remap a refusé l’alias RW";
    }

    vm_prot_t writable = VM_PROT_READ | VM_PROT_WRITE;
    if (vm_protect(mach_task_self(), alias, size, FALSE, writable) != KERN_SUCCESS ||
        vm_protect(mach_task_self(), alias, size, TRUE, writable) != KERN_SUCCESS ||
        !has_protected_range(alias, size, writable, NULL, 0)) {
        vm_deallocate(mach_task_self(), alias, size);
        vm_deallocate(mach_task_self(), base, size);
        return "Protection de l’alias RW refusée";
    }

    *arena = (FHCodeArena){ .rx = base, .rw = alias, .size = size };
    return NULL;
}

bool fh_arena_allocate(FHCodeArena *arena, size_t size, size_t alignment, FHCodeSlice *slice) {
    if (size == 0 || alignment == 0 || alignment > vm_page_size ||
        (alignment & (alignment - 1)) != 0) {
        return false;
    }
    size_t offset = (arena->used + alignment - 1) & ~(alignment - 1);
    if (offset > arena->size || size > arena->size - offset) {
        return false;
    }
    *slice = (FHCodeSlice){ (void *)(arena->rx + offset), (void *)(arena->rw + offset), size };
    arena->used = offset + size;
    return true;
}

void fh_slice_publish(FHCodeSlice slice) {
    sys_dcache_flush(slice.rw, slice.size);
    sys_icache_invalidate(slice.rx, slice.size);
}

void fh_arena_close(FHCodeArena *arena) {
    if (arena->size == 0) {
        return;
    }
    vm_deallocate(mach_task_self(), arena->rw, arena->size);
    vm_deallocate(mach_task_self(), arena->rx, arena->size);
    *arena = (FHCodeArena){0};
}
