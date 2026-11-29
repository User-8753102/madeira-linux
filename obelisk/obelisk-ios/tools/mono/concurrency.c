/* Freestanding Linux x86-64 coverage of shared-mm threads, shared mappings and
 * domain recycling. No libc or installed-prefix writes. */
typedef unsigned long u64;typedef long i64;
static i64 sys6(i64 nr,i64 a,i64 b,i64 c,i64 d,i64 e,i64 f) {
 register i64 r10 __asm__("r10")=d,r8 __asm__("r8")=e,r9 __asm__("r9")=f;i64 ret;
 __asm__ volatile("syscall":"=a"(ret):"a"(nr),"D"(a),"S"(b),"d"(c),"r"(r10),"r"(r8),"r"(r9):"rcx","r11","memory");return ret;
}
#define S(n,a,b,c) sys6(n,(i64)(a),(i64)(b),(i64)(c),0,0,0)
static void die(int code){S(231,code,0,0);__builtin_unreachable();}
static void out(const char*s){u64 n=0;while(s[n])n++;S(1,1,s,n);}
static int eq(const char*a,const char*b){while(*a&&*a==*b){a++;b++;}return *a==*b;}
static void pause_brief(void){i64 ts[2]={0,1000000};S(35,ts,0,0);}
static volatile u64 *shared;static volatile u64 cell=7;
static volatile int child_tid;static unsigned char stacks[2][65536] __attribute__((aligned(16)));
static u64 tls[2];static volatile int worker_bad,worker_done;static i64 root_pid;static int index;
i64 spawn(void*,u64,int*,int*,void(*)(void),u64);
__asm__(".text\nspawn:\nsub $8,%rdi\nmov %r8,(%rdi)\nmov %rcx,%r10\nmov %rsi,%rax\nmov %rdi,%rsi\nmov %rax,%rdi\nmov %r9,%r8\nmov $56,%eax\nsyscall\ntest %rax,%rax\njnz 1f\npop %rax\ncall *%rax\nmov $60,%eax\nxor %edi,%edi\nsyscall\nud2\n1: ret\n");
static void worker(void){
 u64 value;__asm__ volatile("movq %%fs:0,%0":"=r"(value));
 if(value!=tls[index]||S(39,0,0,0)!=root_pid||S(186,0,0,0)==root_pid)worker_bad=1;
 __atomic_fetch_add(&cell,1,__ATOMIC_SEQ_CST);
 worker_done=1;
}
static void worker_zero(void){u64 base=1;S(158,0x1003,&base,0);if(base)worker_bad=1;worker_done=1;}
static void threads(void){
 root_pid=S(39,0,0,0);u64 fs_before=0,fs_after=0;S(158,0x1003,&fs_before,0);
 for(int i=0;i<40;i++){
  index=i&1;tls[index]=0x123400+i;worker_done=0;child_tid=-1;
  i64 tid=spawn(stacks[index]+sizeof stacks[index],0x1390f00,(int*)&child_tid,(int*)&child_tid,worker,(u64)&tls[index]);
  if(tid<0)die(10);
  for(int n=0;__atomic_load_n(&child_tid,__ATOMIC_SEQ_CST)!=0;n++){if(n>5000)die(11);pause_brief();}
  if(!worker_done||worker_bad)die(12);
 }
 S(158,0x1002,&tls[0],0);worker_done=0;child_tid=-1;
 if(spawn(stacks[0]+sizeof stacks[0],0x1390f00,(int*)&child_tid,(int*)&child_tid,worker_zero,0)<0)die(10);
 for(int n=0;__atomic_load_n(&child_tid,__ATOMIC_SEQ_CST)!=0;n++){if(n>5000)die(11);pause_brief();}
 if(!worker_done||worker_bad)die(12);
 S(158,0x1002,fs_before,0);
 S(158,0x1003,&fs_after,0);
 if(cell!=47||fs_before!=fs_after)die(13);
 out("PASS 40 guest threads: shared mm, TLS, distinct tid, clear_child_tid\n");die(0);
}
static volatile int tids[2],ready,go;static volatile u64 parallel_count;
static void worker_parallel(void){
 u64 value;__asm__ volatile("movq %%fs:0,%0":"=r"(value));
 if(value!=0xface01 && value!=0xface02)worker_bad=1;
 __atomic_fetch_add(&ready,1,__ATOMIC_SEQ_CST);
 while(!__atomic_load_n(&go,__ATOMIC_SEQ_CST))S(24,0,0,0);
 for(int i=0;i<10000;i++)__atomic_fetch_add(&parallel_count,1,__ATOMIC_SEQ_CST);
}
static void parallel(void){
 for(int i=0;i<2;i++){
  tls[i]=0xface01+i;tids[i]=-1;
  if(spawn(stacks[i]+sizeof stacks[i],0x1390f00,(int*)&tids[i],(int*)&tids[i],worker_parallel,(u64)&tls[i])<0)die(14);
 }
 while(__atomic_load_n(&ready,__ATOMIC_SEQ_CST)!=2)S(24,0,0,0);
 __atomic_store_n(&go,1,__ATOMIC_SEQ_CST);
 for(int i=0;i<2;i++)for(int n=0;__atomic_load_n(&tids[i],__ATOMIC_SEQ_CST)!=0;n++){if(n>5000)die(15);pause_brief();}
 if(parallel_count!=20000||worker_bad)die(16);
 out("PASS concurrent guest threads: atomic contention, TLS, clear_child_tid\n");die(0);
}
static void worker_group(void){for(;;)S(24,0,0,0);}
static void group(void){
 i64 child=S(57,0,0,0);if(child<0)die(17);
 if(!child){
  if(spawn(stacks[0]+sizeof stacks[0],0x10f00,0,0,worker_group,0)<0)die(18);
  pause_brief();S(231,17,0,0);__builtin_unreachable();
 }
 int status=0;if(S(61,child,&status,0)!=child||status!=(17<<8)||cell!=7)die(19);
 out("PASS exit_group kills guest siblings, preserves other domain\n");die(0);
}
static void mappings(int file,int code){
 i64 fd=-1;
 if(file){fd=S(2,"/scratch/mono-shared",0x242,0600);if(fd<0||S(77,fd,16384,0))die(20);}
 i64 mem=sys6(9,0,16384,code?7:3,file?1:0x21,fd,0);if(mem<0)die(21);shared=(volatile u64*)mem;
 shared[0]=1;shared[1]=0;
 if(code){unsigned char*b=(void*)shared;b[0]=0xb8;b[1]=1;b[2]=b[3]=b[4]=0;b[5]=0xc3;if(((int(*)(void))shared)()!=1)die(22);}
 i64 child=S(57,0,0,0);if(child<0)die(23);
 if(!child){if(code)((volatile unsigned char*)shared)[1]=2;else shared[0]=2;shared[1]=1;S(60,0,0,0);__builtin_unreachable();}
 int status=-1;if(S(61,child,&status,0)!=child||status)die(24);
 if(code){if(((int(*)(void))shared)()!=2)die(25);}else if(shared[0]!=2)die(26);
 if(shared[1]!=1)die(27);
 if(file){S(3,fd,0,0);S(87,"/scratch/mono-shared",0,0);}
 out(code?"PASS shared executable: cross-domain SMC full\n":file?"PASS MAP_SHARED file across fork\n":"PASS MAP_SHARED anonymous across fork\n");die(0);
}
static void remote_code(void) {
  i64 mem = sys6(9, 0, 16384, 7, 0x22, -1, 0);
  if (mem < 0) die(40);
  volatile u64* code = (volatile u64*)mem;
  int (*run)(void) = (int (*)(void))mem;
  // mov eax, 1; ret. Populate the translation in both private domains.
  *code = 0xc300000001b8UL;
  if (run() != 1) die(41);

  int ready_pipe[2], resume_pipe[2];
  if (S(22, ready_pipe, 0, 0) || S(22, resume_pipe, 0, 0)) die(42);
  i64 child = S(57, 0, 0, 0);
  if (child < 0) die(43);
  char token = 1;
  if (!child) {
    S(3, ready_pipe[0], 0, 0);
    S(3, resume_pipe[1], 0, 0);
    if (run() != 1) die(44);
    if (S(1, ready_pipe[1], &token, 1) != 1 || S(0, resume_pipe[0], &token, 1) != 1) die(45);
    if (*code != 0xc300000002b8UL) die(46);
    die(run() == 2 ? 0 : 47);
  }

  S(3, ready_pipe[1], 0, 0);
  S(3, resume_pipe[0], 0, 0);
  if (S(0, ready_pipe[0], &token, 1) != 1) die(48);
  u64 replacement = 0xc300000002b8UL;
  struct { u64 base, len; } local = {(u64)&replacement, sizeof replacement},
                            remote = {(u64)code, sizeof replacement};
  if (sys6(311, child, (i64)&local, 1, (i64)&remote, 1, 0) != sizeof replacement) die(49);
  if (S(1, resume_pipe[1], &token, 1) != 1) die(50);
  int status = 0;
  if (S(61, child, &status, 0) != child) die(51);
  if (status) die((status & 0x7f) ? 52 : status >> 8);
  if (*code != 0xc300000001b8UL || run() != 1) die(53);
  out("PASS remote executable write: target translation invalidated, caller preserved\n");
  die(0);
}
static void recycle(void){
 for(int i=0;i<40;i++){
  i64 child=S(57,0,0,0);if(child<0)die(30);
  if(!child){cell=99;S(60,37,0,0);__builtin_unreachable();}
  int status=0;if(S(61,child,&status,0)!=child||status!=(37<<8)||cell!=7)die(31);
  pause_brief();
 }
 out("PASS 40 sequential forks: reusable domains, private COW\n");die(0);
}
static void admission(void){
 if(S(56,0x211,0,0)!=-22)die(34); /* CLONE_FS without CLONE_VM: invalid in all modes */
 if(S(56,0x40011,0,0)!=-38)die(33); /* CLONE_SYSVSEM: unsupported for private mono clones */
 for(int i=0;i<40;i++){if(S(57,0,0,0)!=-11||cell!=7)die(32);cell=8;cell=7;}
 out("PASS 40 failed admissions: parent preserved, domains reusable\n");die(0);
}
static void kill_churn(void){
 for(int i=0;i<12;i++){
  i64 child=S(57,0,0,0);if(child<0)die(34);
  if(!child){for(;;)cell++;}
  pause_brief();if(S(62,child,15,0))die(35);
  int status=0;if(S(61,child,&status,0)!=child||status!=15||cell!=7)die(36);
 }
 out("PASS signals across domains during 12 create/destroy cycles\n");die(0);
}
void main_(u64 argc,char**argv){if(argc!=2)die(2);if(eq(argv[1],"threads"))threads();if(eq(argv[1],"parallel"))parallel();if(eq(argv[1],"group"))group();if(eq(argv[1],"shared-anon"))mappings(0,0);if(eq(argv[1],"shared-file"))mappings(1,0);if(eq(argv[1],"shared-code"))mappings(0,1);if(eq(argv[1],"remote-code"))remote_code();if(eq(argv[1],"recycle"))recycle();if(eq(argv[1],"admission"))admission();if(eq(argv[1],"kill"))kill_churn();die(2);}
__asm__(".text\n.globl _start\n_start:\nxor %ebp,%ebp\nmov (%rsp),%rdi\nlea 8(%rsp),%rsi\nand $-16,%rsp\ncall main_\nud2\n");
