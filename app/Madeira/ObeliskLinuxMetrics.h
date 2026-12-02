#pragma once
#include <stdint.h>

/* Measurement build (2 Dec 2026): one memory sample of this process, for ObeliskLinuxMetrics
 * (ObeliskLinux.swift). Read only. Bytes unless named otherwise. */
struct ObeliskLinuxMetricsData {
    uint64_t phys_footprint, resident, compressed;     /* task_info(TASK_VM_INFO) */
    uint64_t available;                                 /* os_proc_available_memory() */
    uint64_t free_bytes, speculative_bytes, inactive_bytes, compressor_bytes; /* host_statistics64 */
    uint64_t compressions, decompressions;              /* host-wide counters (pages) */
    uint64_t disk_read, disk_written, pageins;          /* proc_pid_rusage: whole process */
    uint64_t donor_used, donor_peak, donor_total;       /* LKD lkd_swap_donor_stat */
    uint64_t swap_disk;                                 /* LKD mm_swap_stat: swap file blocks on disk */
    int lkd_counters;                                   /* bit 0: donor stat found, bit 1: swap stat found */
};
void ObeliskLinuxMetricsSample(struct ObeliskLinuxMetricsData *out);
