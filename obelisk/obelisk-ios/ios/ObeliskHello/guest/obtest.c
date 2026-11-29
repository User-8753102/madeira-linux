/* obtest : témoin Linux x86-64 statique, sans libc, pour ObeliskHello (J3.1).
 *   obtest hello            écrit « hello LKD » et rend 0
 *   obtest now              écrit l'horloge monotone en ms (horodatage des essais)
 *   obtest threads N        crée N threads (clone CLONE_VM|CLONE_THREAD), vivant ensemble 300 ms, attend leur fin
 *   obtest alloc MIO        projette MIO Mio anonymes, écrit chaque page de 4 Kio, relit, libère
 *   obtest swapbench MIO    mesure les passes et les lectures les plus lentes par bloc hôte de 16 Kio
 * Sortie 0 si le contrôle passe, 1 sinon. */
typedef unsigned long u64;
typedef long i64;

static i64 sys6(i64 n, i64 a, i64 b, i64 c, i64 d, i64 e, i64 f) {
    i64 r;
    register i64 r10 __asm__("r10") = d, r8 __asm__("r8") = e, r9 __asm__("r9") = f;
    __asm__ volatile("syscall" : "=a"(r) : "a"(n), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
    return r;
}
#define sys3(n, a, b, c) sys6(n, (i64)(a), (i64)(b), (i64)(c), 0, 0, 0)
enum { SYS_nanosleep = 35, SYS_write = 1, SYS_mmap = 9, SYS_munmap = 11, SYS_clone = 56, SYS_exit = 60, SYS_exit_group = 231, SYS_futex = 202, SYS_getrusage = 98, SYS_clock_gettime = 228 };

static u64 len(const char *s) { u64 n = 0; while (s[n]) n++; return n; }
static void out(const char *s) { sys3(SYS_write, 1, s, len(s)); }
static void outn(u64 v) {
    char b[24]; int i = 23; b[i] = 0;
    do { b[--i] = (char)('0' + v % 10); v /= 10; } while (v);
    out(b + i);
}
static u64 parse(const char *s) { u64 v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + (u64)(*s++ - '0'); return v; }
static int eq(const char *a, const char *b) { while (*a && *a == *b) a++, b++; return *a == *b; }
static u64 now_ns(void) { i64 ts[2]; sys3(SYS_clock_gettime, 1, ts, 0); return (u64)ts[0] * 1000000000 + (u64)ts[1]; }
static u64 now_ms(void) { return now_ns() / 1000000; }
static __attribute__((noreturn)) void quit(int code) { sys3(SYS_exit_group, code, 0, 0); for (;;) {} }

/* ---- threads ---- */
#define MAX_THREADS 256
#define STACK (64 * 1024)
static volatile int tids[MAX_THREADS];
static volatile u64 marks[MAX_THREADS];
static volatile int started;
static volatile int wanted;

static void worker(u64 index) {
    __atomic_add_fetch(&started, 1, __ATOMIC_SEQ_CST);
    u64 x = index + 1;
    for (int i = 0; i < 100000; i++) x = x * 6364136223846793005ull + 1442695040888963407ull;
    marks[index] = x | 1;
    /* Tous les threads vivent ensemble au moins 300 ms : l'hôte peut compter ses threads. */
    while (__atomic_load_n(&started, __ATOMIC_SEQ_CST) < wanted) {}
    i64 ts[2] = {0, 300000000};
    sys3(SYS_nanosleep, ts, 0, 0);
    sys3(SYS_exit, 0, 0, 0);   /* fin du thread seul ; CLONE_CHILD_CLEARTID réveille l'attente */
    for (;;) {}
}

/* clone(flags, stack, ptid, ctid, tls) : l'enfant repart sur la pile neuve et appelle worker(index). */
static i64 spawn(u64 index, char *stack_top) {
    const i64 flags = 0x100 | 0x200 | 0x400 | 0x800 | 0x10000 | 0x40000 | 0x200000 | 0x1000000;
    /* CLONE_VM|FS|FILES|SIGHAND|THREAD|SYSVSEM|CHILD_CLEARTID|CHILD_SETTID */
    u64 *sp = (u64 *)stack_top;
    *--sp = index;
    i64 r;
    register i64 r10 __asm__("r10") = (i64)&tids[index];
    register i64 r8 __asm__("r8") = 0;
    __asm__ volatile(
        "syscall\n\t"
        "test %%rax, %%rax\n\t"
        "jnz 1f\n\t"
        "pop %%rdi\n\t"
        "and $-16, %%rsp\n\t"
        "call *%[fn]\n\t"
        "ud2\n"
        "1:"
        : "=a"(r)
        : "a"((i64)SYS_clone), "D"(flags), "S"((i64)sp), "d"(0), "r"(r10), "r"(r8), [fn] "r"(worker)
        : "rcx", "r11", "memory");
    return r;
}

static int run_threads(u64 n) {
    if (n == 0 || n > MAX_THREADS) { out("threads: nombre invalide\n"); return 1; }
    u64 bytes = n * STACK;
    char *stacks = (char *)sys6(SYS_mmap, 0, (i64)bytes, 3, 0x22, -1, 0);
    if ((i64)stacks < 0) { out("threads: mmap des piles refusé\n"); return 1; }
    u64 t0 = now_ms();
    wanted = (int)n;
    for (u64 i = 0; i < n; i++) {
        tids[i] = -1;
        i64 r = spawn(i, stacks + (i + 1) * STACK);
        if (r < 0) { out("threads: clone refusé au thread "); outn(i); out("\n"); return 1; }
    }
    for (u64 i = 0; i < n; i++) {
        int t;
        while ((t = tids[i]) != 0) sys6(SYS_futex, (i64)&tids[i], 0 /* FUTEX_WAIT */, t, 0, 0, 0);
    }
    u64 ok = 0;
    for (u64 i = 0; i < n; i++) ok += marks[i] != 0;
    out("threads: "); outn(ok); out("/"); outn(n); out(" terminés en "); outn(now_ms() - t0); out(" ms\n");
    sys3(SYS_munmap, stacks, bytes, 0);
    return ok == n ? 0 : 1;
}

/* ---- allocation touchée ---- */
static int run_alloc(u64 mib) {
    u64 bytes = mib << 20;
    u64 t0 = now_ms();
    volatile unsigned char *p = (unsigned char *)sys6(SYS_mmap, 0, (i64)bytes, 3, 0x22, -1, 0);
    if ((i64)p < 0) { out("alloc: mmap refusé ("); outn((u64)-(i64)p); out(")\n"); return 1; }
    for (u64 o = 0; o < bytes; o += 4096) p[o] = (unsigned char)(o >> 12);
    u64 t1 = now_ms(), bad = 0;
    for (u64 o = 0; o < bytes; o += 4096) bad += p[o] != (unsigned char)(o >> 12);
    out("alloc: "); outn(mib); out(" Mio écrits en "); outn(t1 - t0); out(" ms, relus en "); outn(now_ms() - t1);
    out(" ms, "); outn(bad); out(" erreurs\n");
    sys3(SYS_munmap, p, bytes, 0);
    return bad ? 1 : 0;
}

// LKD remplit ru_majflt de RUSAGE_SELF avec le compteur du processus Darwin.
static u64 major_faults(void) {
    i64 usage[18] = {0};
    sys3(SYS_getrusage, 0, usage, 0);
    return (u64)usage[7];
}

static void swap_pass(const char *phase, u64 mib, u64 ns, u64 faults) {
    out("swapbench "); out(phase); out(" Mio="); outn(mib); out(" ns="); outn(ns);
    out(" majflt="); outn(faults); out("\n");
}

static int run_swapbench(u64 mib) {
    if (mib != 2048 && mib != 4096 && mib != 6144) return 2;
    const u64 bytes = mib << 20, guest_page = 4096, host_page = 16384;
    volatile u64 *p = (u64 *)sys6(SYS_mmap, 0, (i64)bytes, 3, 0x22, -1, 0);
    if ((i64)p < 0) { out("swapbench: mmap refusé ("); outn((u64)-(i64)p); out(")\n"); return 1; }

    u64 faults = major_faults(), begin = now_ns();
    for (u64 offset = 0; offset < bytes; offset += guest_page) p[offset / 8] = offset + 1;
    swap_pass("écriture", mib, now_ns() - begin, major_faults() - faults);

    // Une paire d'horodatages par bloc de 16 Kio. Le temps inclut l'attente éventuelle du
    // noyau et le bruit d'ordonnancement. Le compteur de défauts majeurs est celui de la passe.
    u64 longest[8] = {0}, bad = 0;
    faults = major_faults();
    begin = now_ns();
    for (u64 offset = 0; offset < bytes; offset += host_page) {
        u64 start = now_ns();
        bad += p[offset / 8] != offset + 1;
        u64 ns = now_ns() - start;
        for (u64 within = guest_page; within < host_page; within += guest_page)
            bad += p[(offset + within) / 8] != offset + within + 1;
        if (ns > longest[7]) {
            unsigned i = 7;
            while (i > 0 && ns > longest[i - 1]) { longest[i] = longest[i - 1]; --i; }
            longest[i] = ns;
        }
    }
    swap_pass("relecture-instrumentée", mib, now_ns() - begin, major_faults() - faults);
    out("swapbench pics_ns");
    for (unsigned i = 0; i < 8; ++i) { out(" "); outn(longest[i]); }
    out("\n");

    faults = major_faults();
    begin = now_ns();
    for (u64 offset = 0; offset < bytes; offset += guest_page) bad += p[offset / 8] != offset + 1;
    swap_pass("seconde-relecture", mib, now_ns() - begin, major_faults() - faults);
    out("swapbench erreurs="); outn(bad); out("\n");
    sys3(SYS_munmap, p, bytes, 0);
    return bad ? 1 : 0;
}

int start_c(u64 *sp) {
    i64 argc = (i64)sp[0];
    char **argv = (char **)(sp + 1);
    if (argc < 2 || eq(argv[1], "hello")) { out("hello LKD\n"); return 0; }
    if (eq(argv[1], "now")) { outn(now_ms()); out("\n"); return 0; }
    if (eq(argv[1], "threads") && argc > 2) return run_threads(parse(argv[2]));
    if (eq(argv[1], "alloc") && argc > 2) return run_alloc(parse(argv[2]));
    if (eq(argv[1], "swapbench") && argc > 2) return run_swapbench(parse(argv[2]));
    out("obtest: usage hello | threads N | alloc MIO | swapbench MIO\n");
    return 2;
}

__asm__(".globl _start\n_start:\n\txor %ebp, %ebp\n\tmov %rsp, %rdi\n\tand $-16, %rsp\n\tcall start_c\n\tmov %eax, %edi\n\tmov $231, %eax\n\tsyscall\n\tud2\n");
