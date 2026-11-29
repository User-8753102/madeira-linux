#include "JetsamProbe.h"
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <os/proc.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>

#define MIB (1024ull * 1024)
#define GIB (1024ull * MIB)
#define STEP (64ull * MIB)
#define FILE_BYTES (10ull * GIB)
#define MAX_ANON_STEPS 192

int jp_debugged(void)
{
    // XNU csops(CS_OPS_STATUS) and CS_DEBUGGED, read-only and for this process.
    int (*status)(pid_t, unsigned int, void *, size_t) = dlsym(RTLD_DEFAULT, "csops");
    uint32_t flags = 0;
    if (!status || status(getpid(), 0, &flags, sizeof flags)) return -1;
    return (flags & 0x10000000u) != 0;
}

static uint64_t now_ns(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static uint64_t blocks(int fd)
{
    struct stat st;
    return fstat(fd, &st) ? 0 : (uint64_t)st.st_blocks * 512;
}

static int record(FILE *out, const char *event, uint64_t bytes, uint64_t disk,
                  uint64_t elapsed_ns, int error, uint64_t check)
{
    task_vm_info_data_t vm = {0};
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    kern_return_t result = task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&vm, &count);
    uint64_t footprint = result == KERN_SUCCESS && count >= TASK_VM_INFO_REV1_COUNT
        ? vm.phys_footprint : 0;
    if (fprintf(out, "%s,%llu,%llu,%zu,%llu,%llu,%d,%llu,%d\n", event,
                (unsigned long long)bytes, (unsigned long long)footprint, os_proc_available_memory(),
                (unsigned long long)disk, (unsigned long long)elapsed_ns, error,
                (unsigned long long)check, result) < 0 || fflush(out) || fsync(fileno(out)))
        return -1;
    return 0;
}

static int anonymous_probe(int mode, FILE *out, unsigned steps)
{
    void *regions[MAX_ANON_STEPS] = {0};
    unsigned done = 0;
    int error = 0;
    for (unsigned i = 0; i < steps; i++) {
        uint64_t begin = now_ns();
        void *region = mmap(NULL, STEP, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANON, -1, 0);
        if (region == MAP_FAILED) { error = errno; break; }
        regions[done++] = region;
        if (mode == 0) arc4random_buf(region, STEP);
        else memset(region, 0x5a, STEP);
        if (record(out, "anonymous", done * STEP, 0, now_ns() - begin, 0, 0)) {
            error = EIO;
            break;
        }
    }
    record(out, error ? "anonymous_error" : "anonymous_cap", done * STEP, 0, 0, error, 0);
    for (unsigned i = 0; i < done; i++) munmap(regions[i], STEP);
    return error;
}

static int file_probe(FILE *out, const char *scratch, unsigned steps)
{
    struct statfs fs;
    if (statfs(scratch, &fs)) return errno;
    uint64_t length = steps * STEP;
    if ((uint64_t)fs.f_bavail * fs.f_bsize < length + GIB) return ENOSPC;
    char *path;
    if (asprintf(&path, "%s/obelisk-jetsam-XXXXXX", scratch) < 0) return ENOMEM;
    int fd = mkstemp(path);
    int error = fd < 0 ? errno : 0;
    if (fd >= 0 && unlink(path)) error = errno;
    free(path);
    if (error) { if (fd >= 0) close(fd); return error; }
    if (ftruncate(fd, length)) { error = errno; close(fd); return error; }
    char *mapping = mmap(NULL, length, PROT_READ | PROT_WRITE, MAP_SHARED, fd, 0);
    if (mapping == MAP_FAILED) { error = errno; close(fd); return error; }

    for (uint64_t offset = 0; offset < length; offset += STEP) {
        uint64_t start = now_ns();
        arc4random_buf(mapping + offset, STEP);
        if (record(out, "file_written", offset + STEP, blocks(fd), now_ns() - start, 0, 0)) {
            error = EIO;
            break;
        }
        start = now_ns();
        if (msync(mapping + offset, STEP, MS_SYNC)) { error = errno; break; }
        if (record(out, "file_flushed", offset + STEP, blocks(fd), now_ns() - start, 0, 0)) {
            error = EIO;
            break;
        }
    }
    munmap(mapping, length);
    if (error) { close(fd); return error; }

    size_t page = getpagesize();
    size_t span = length < GIB ? (size_t)length : GIB;
    volatile unsigned char *readback = mmap(NULL, span, PROT_READ, MAP_SHARED, fd, 0);
    if (readback == MAP_FAILED) { error = errno; close(fd); return error; }
    uint64_t sum = 0;
    uint64_t start = now_ns();
    for (size_t i = 0; i < span; i += page) sum += readback[i];
    record(out, "file_read", span, blocks(fd), now_ns() - start, 0, sum);
    munmap((void *)readback, span);

    fpunchhole_t hole = {.fp_offset = 0, .fp_length = span};
    record(out, "before_punch", span, blocks(fd), 0, 0, 0);
    start = now_ns();
    if (fcntl(fd, F_PUNCHHOLE, &hole)) error = errno;
    record(out, "punch", span, blocks(fd), now_ns() - start, error, 0);
    if (!error) {
        readback = mmap(NULL, span, PROT_READ, MAP_SHARED, fd, 0);
        if (readback == MAP_FAILED) error = errno;
        else {
            uint64_t nonzero = 0;
            for (size_t i = 0; i < span; i++) nonzero += readback[i] != 0;
            error = nonzero ? EIO : 0;
            record(out, "punch_verify", span, blocks(fd), 0, error, nonzero);
            munmap((void *)readback, span);
        }
    }
    close(fd);
    return error;
}

int jp_run(int mode, const char *journal, const char *scratch, unsigned max_steps)
{
    if (mode < 0 || mode > 2) return EINVAL;
    FILE *out = fopen(journal, "w");
    if (!out) return errno;
    fprintf(out, "event,bytes,phys_footprint,available,disk_bytes,elapsed_ns,errno,check,task_info\n");
    int error = record(out, "start", 0, 0, 0, 0, getpagesize()) ? EIO : 0;
    unsigned limit = mode == 2 ? FILE_BYTES / STEP : MAX_ANON_STEPS;
    unsigned steps = max_steps && max_steps < limit ? max_steps : limit;
    if (!error && record(out, "debug_status", 0, 0, 0, 0, (uint64_t)(jp_debugged() + 1))) error = EIO;
    if (!error)
        error = mode == 2 ? file_probe(out, scratch, steps) : anonymous_probe(mode, out, steps);
    record(out, "end", 0, 0, 0, error, 0);
    fclose(out);
    return error;
}
