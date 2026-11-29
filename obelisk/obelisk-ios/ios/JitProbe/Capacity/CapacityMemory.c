#include "CapacityBridge.h"
#include <mach/mach.h>

bool jp_capacity_release_rx(void *region, size_t length) {
    vm_address_t base = (vm_address_t)(uintptr_t)region;
    if (base == 0 || base == UINTPTR_MAX || base % vm_page_size != 0 ||
        length == 0 || length % vm_page_size != 0 || length > UINTPTR_MAX - base) {
        return false;
    }

    vm_address_t address = base;
    vm_size_t size = 0;
    vm_region_basic_info_data_64_t info;
    mach_msg_type_number_t count = VM_REGION_BASIC_INFO_COUNT_64;
    mach_port_t object = MACH_PORT_NULL;
    kern_return_t status = vm_region_64(mach_task_self(), &address, &size,
        VM_REGION_BASIC_INFO_64, (vm_region_info_t)&info, &count, &object);
    if (MACH_PORT_VALID(object)) {
        mach_port_deallocate(mach_task_self(), object);
    }
    if (status != KERN_SUCCESS || address != base || size != length ||
        info.protection != (VM_PROT_READ | VM_PROT_EXECUTE)) {
        return false;
    }

    return vm_deallocate(mach_task_self(), base, length) == KERN_SUCCESS;
}
