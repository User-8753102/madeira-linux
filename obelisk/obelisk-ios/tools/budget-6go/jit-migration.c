/* Freestanding Linux x86-64 witness for OBELISK_JIT_MIGRATE (patches/budget-6go).
 *
 * A worker thread runs hot() once, so that its blocks sit in its lookup caches, then sleeps in futex. While it sleeps,
 * the main thread writes and runs enough distinct guest functions to fill the shared code buffer, which makes FEX
 * replace it. The main thread then wakes the worker, which runs hot() again from its caches and reports the result.
 * Each of ROUNDS rounds repeats this. The main thread checks every result against its own run of hot().
 *
 * Round 0 generates nothing, so that the worker has compiled its whole path (futex return included) before any
 * replacement: from then on it never misses, as a game thread that wakes up into code it already ran.
 *
 *   jit-migration [BLOCKS [futex|read|nanosleep|sleeper]]
 *     BLOCKS   distinct generated functions per round (default 30000)
 *     read     block in read on a pipe.
 *     nanosleep  block in a one-second nanosleep.
 *     sleeper  also start a second thread that sleeps in futex until the end and is never woken: with the patch it
 *              keeps the generation it compiled in (the known limit), which the JIT log shows as holders=1.
 *
 * Exit 0 and "PASS" when every result matches. No libc. */
typedef unsigned long u64; typedef long i64; typedef unsigned char u8;
static i64 sys6(i64 nr, i64 a, i64 b, i64 c, i64 d, i64 e, i64 f) {
  register i64 r10 __asm__("r10") = d, r8 __asm__("r8") = e, r9 __asm__("r9") = f; i64 ret;
  __asm__ volatile("syscall" : "=a"(ret) : "a"(nr), "D"(a), "S"(b), "d"(c), "r"(r10), "r"(r8), "r"(r9) : "rcx", "r11", "memory");
  return ret;
}
#define S(n, a, b, c) sys6(n, (i64)(a), (i64)(b), (i64)(c), 0, 0, 0)
static void die(int code) { S(231, code, 0, 0); __builtin_unreachable(); }
static void out(const char* s) { u64 n = 0; while (s[n]) n++; S(1, 1, s, n); }
static void outnum(const char* label, u64 v) {
  char b[40]; int i = 39; b[i] = 0; b[--i] = '\n';
  do { b[--i] = '0' + v % 10; v /= 10; } while (v);
  out(label); out(b + i);
}
static u64 parse(const char* s) { u64 v = 0; while (*s >= '0' && *s <= '9') v = v * 10 + (*s++ - '0'); return v; }
static int eq(const char* a, const char* b) { while (*a && *a == *b) { a++; b++; } return *a == *b; }

static void futex_wait(volatile int* addr, int val) { S(202, addr, 128 /* FUTEX_WAIT_PRIVATE */, val); }
static void futex_wake(volatile int* addr) { S(202, addr, 129 /* FUTEX_WAKE_PRIVATE */, 0x7fffffff); }

i64 spawn(void*, u64, int*, int*, void (*)(void), u64);
__asm__(".text\nspawn:\nsub $8,%rdi\nmov %r8,(%rdi)\nmov %rcx,%r10\nmov %rsi,%rax\nmov %rdi,%rsi\nmov %rax,%rdi\nmov %r9,%r8\n"
        "mov $56,%eax\nsyscall\ntest %rax,%rax\njnz 1f\npop %rax\ncall *%rax\nmov $60,%eax\nxor %edi,%edi\nsyscall\nud2\n1: ret\n");

#define ROUNDS 4 /* round 0 generates nothing: it puts the worker's whole path in its caches */
static volatile int seq, quit, sleeper_word, child_tid[2];
enum wait_kind { WAIT_FUTEX, WAIT_READ, WAIT_NANOSLEEP };
static enum wait_kind wait_kind;
static volatile int about_to_wait;
static int pipe_fds[2];
static u64 results[ROUNDS + 1], tls[2];
static unsigned char stacks[2][65536] __attribute__((aligned(16)));

/* A few blocks with a loop, enough that the worker's working set is real code and not one block. */
__attribute__((noinline)) static u64 hot(u64 x) {
  u64 h = 0x9e3779b97f4a7c15ul ^ x;
  for (int i = 0; i < 2000; i++) {
    h ^= h >> 29; h *= 0xbf58476d1ce4e5b9ul;
    if (h & 1) h += (u64)i * 3; else h ^= (u64)i << 7;
  }
  return h;
}

static void worker_wait(int round) {
  const int want = 2 * round;
  __atomic_store_n(&about_to_wait, round + 1, __ATOMIC_RELEASE);
  if (wait_kind == WAIT_READ) {
    u8 value = 0;
    if (S(0, pipe_fds[0], &value, 1) != 1 || value != (u8)round) die(40);
  } else if (wait_kind == WAIT_NANOSLEEP) {
    i64 ts[2] = {1, 0};
    if (S(35, ts, 0, 0)) die(41);
  }
  while (__atomic_load_n(&seq, __ATOMIC_SEQ_CST) == want) futex_wait(&seq, want);
}

static void release_worker(int round) {
  __atomic_store_n(&seq, 2 * round + 1, __ATOMIC_SEQ_CST);
  if (wait_kind == WAIT_READ) {
    u8 value = (u8)round;
    if (S(1, pipe_fds[1], &value, 1) != 1) die(42);
  }
  futex_wake(&seq);
}

static void worker(void) {
  results[0] = hot(1000); /* compiled into the first generation */
  /* One loop for the rounds and for the end: after round 0 the worker never runs code it has not run before. */
  for (int r = 0;; r++) {
    worker_wait(r);
    if (__atomic_load_n(&quit, __ATOMIC_SEQ_CST)) break;
    results[r + 1] = hot(1000 + r + 1); /* from the caches, unless the thread migrated */
    __atomic_store_n(&seq, 2 * r + 2, __ATOMIC_SEQ_CST);
    futex_wake(&seq);
  }
}

static void sleeper(void) {
  hot(7);
  for (;;) futex_wait(&sleeper_word, 0);
}

/* mov eax, imm32 ; add eax, edi ; ret -- 8 bytes, one function every 16 bytes. */
static u64 generate_and_run(u8* code, u64 first, u64 count) {
  for (u64 i = 0; i < count; i++) {
    u8* p = code + (first + i) * 16;
    unsigned imm = (unsigned)((first + i) * 7 + 3);
    p[0] = 0xb8; p[1] = imm; p[2] = imm >> 8; p[3] = imm >> 16; p[4] = imm >> 24;
    p[5] = 0x01; p[6] = 0xf8; p[7] = 0xc3;
  }
  u64 sum = 0;
  for (u64 i = 0; i < count; i++) {
    unsigned (*f)(unsigned) = (unsigned (*)(unsigned))(code + (first + i) * 16);
    unsigned v = f(5);
    if (v != (unsigned)((first + i) * 7 + 3 + 5)) die(20);
    sum += v;
  }
  return sum;
}

__attribute__((used)) static void main_c(u64* sp) {
  int argc = (int)sp[0]; char** argv = (char**)(sp + 1);
  u64 blocks = argc > 1 ? parse(argv[1]) : 30000;
  int with_sleeper = argc > 2 && eq(argv[2], "sleeper");
  if (argc > 2 && eq(argv[2], "read")) wait_kind = WAIT_READ;
  if (argc > 2 && eq(argv[2], "nanosleep")) wait_kind = WAIT_NANOSLEEP;
  if (!blocks) die(2);
  if (wait_kind == WAIT_READ && S(22, pipe_fds, 0, 0)) die(4);
  /* Each round writes its own pages: no write lands on a page that already holds translated code. */
  const u64 per_round = (blocks * 16 + 0xffff) & ~0xfffful;
  u8* code = (u8*)sys6(9, 0, per_round * (ROUNDS - 1), 7, 0x22, -1, 0); /* PROT_RWX, MAP_PRIVATE|MAP_ANONYMOUS */
  if ((i64)code < 0 && (i64)code > -4096) die(3);

  child_tid[0] = -1;
  if (spawn(stacks[0] + sizeof stacks[0], 0x1390f00, (int*)&child_tid[0], (int*)&child_tid[0], worker, (u64)&tls[0]) < 0) die(10);
  if (with_sleeper) {
    child_tid[1] = -1;
    if (spawn(stacks[1] + sizeof stacks[1], 0x1390f00, (int*)&child_tid[1], (int*)&child_tid[1], sleeper, (u64)&tls[1]) < 0) die(10);
  }
  /* Also let the optional permanent sleeper pin the initial buffer. */
  if (with_sleeper) {
    i64 ts[2] = {0, 200000000};
    S(35, ts, 0, 0);
  }

  for (int r = 0; r < ROUNDS; r++) {
    while (__atomic_load_n(&about_to_wait, __ATOMIC_ACQUIRE) != r + 1) {
      i64 ts[2] = {0, 1000000};
      S(35, ts, 0, 0);
    }
    if (r > 0) {
      i64 ts[2] = {0, 20000000};
      S(35, ts, 0, 0);
      outnum("round generated sum=", generate_and_run(code + (r - 1) * per_round, 0, blocks));
    }
    release_worker(r);
    while (__atomic_load_n(&seq, __ATOMIC_SEQ_CST) == 2 * r + 1) futex_wait(&seq, 2 * r + 1);
  }
  /* results[r + 1] was stored before seq moved on: the worker is asleep in the same wait as every round, holding what it holds. */
  for (int r = 0; r <= ROUNDS; r++) {
    if (results[r] != hot(1000 + r)) { outnum("FAIL round ", r); die(30 + r); }
  }
  i64 now[2]; S(228, 0 /* CLOCK_REALTIME */, now, 0);
  out(with_sleeper ? "PASS worker results match (sleeper still asleep)\n" : "PASS worker results match\n");
  outnum("pass_ms=", (u64)now[0] * 1000 + (u64)now[1] / 1000000);
  /* Stay a moment with the worker asleep, so that the JIT log shows which buffers it holds. */
  i64 ts2[2] = {0, 300000000}; S(35, ts2, 0, 0);
  __atomic_store_n(&quit, 1, __ATOMIC_SEQ_CST);
  release_worker(ROUNDS);
  for (;;) { /* the worker clears child_tid when it ends */
    int t = __atomic_load_n(&child_tid[0], __ATOMIC_SEQ_CST);
    if (t == 0) break;
    futex_wait(&child_tid[0], t);
  }
  out("END\n");
  die(0);
}

__asm__(".text\n.globl _start\n_start:\nmov %rsp,%rdi\nand $-16,%rsp\ncall main_c\nud2\n");
