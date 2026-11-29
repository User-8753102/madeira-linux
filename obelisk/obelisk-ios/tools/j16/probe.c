/* SPDX-License-Identifier: MIT
 * Freestanding x86-64 Linux regression probe. No libc, EAC, or game dependency.
 * One operation per process; a signal handler records Linux signal metadata.
 */
typedef unsigned long u64;
typedef long i64;
static i64 call4(i64 nr, i64 a, i64 b, i64 c, i64 d) {
  register i64 r10 __asm__("r10") = d; i64 ret;
  __asm__ volatile("syscall" : "=a"(ret) : "a"(nr), "D"(a), "S"(b), "d"(c), "r"(r10) : "rcx", "r11", "memory");
  return ret;
}
static void quit(int code) { call4(231, code, 0, 0, 0); __builtin_unreachable(); }
static void put(const char *s, u64 n) { call4(1, 1, (i64)s, n, 0); }
static void hex(u64 n) {
  char s[17]; const char *digits="0123456789abcdef";
  for (int i=0;i<16;i++) s[i]=digits[(n>>(60-i*4))&15]; s[16]=' ';
  put(s,17);
}
struct info { int signo, error, code, pad; u64 addr; };
struct context { u64 flags, link, stack_sp, stack_flags, stack_size; u64 regs[18]; unsigned short cs,gs,fs,ss; u64 err,trap,mask,cr2; };
static volatile u64 expect_rip;
static unsigned char altstack[65536] __attribute__((aligned(64)));
static void fault(int sig, struct info *si, struct context *uc) {
  put("FAULT ",6); hex(sig); hex(si->code); hex(si->addr); hex(uc->trap); hex(uc->err); hex(uc->regs[16]); hex(expect_rip); put("\n",1);
  quit(sig==11 || sig==7 ? 128+sig : 1);
}
void restore(void);
__asm__(".text\nrestore:\nmov $15,%eax\nsyscall\n");
struct action { u64 handler, flags, restorer, mask; };
static u64 parse(const char *s) {
  u64 n=0; if(s[0]=='0' && s[1]=='x') s+=2;
  for(;*s;s++) { unsigned c=*s; unsigned v=c>='a'?c-'a'+10:c-'0'; if(v>15) quit(2); n=(n<<4)|v; } return n;
}
static int eq(const char *a,const char *b) { while(*a&&*a==*b) {a++;b++;}return *a==*b; }
static unsigned char copybuf[64];
static unsigned char fximage[1024] __attribute__((aligned(64)));
static unsigned int futexword;
/* Map the 16 KiB host page holding addr (inside the window), so that only the part
 * past the window end can fault. */
static void map_tail(u64 addr) {
  register i64 r10 __asm__("r10")=0x32; register i64 r8 __asm__("r8")=-1; register i64 r9 __asm__("r9")=0;
  u64 page=addr&~0x3fffUL; i64 mapped;
  __asm__ volatile("syscall":"=a"(mapped):"a"(9),"D"(page),"S"(16384),"d"(3),"r"(r10),"r"(r8),"r"(r9):"rcx","r11","memory");
  if((u64)mapped!=page) quit(5);
}
/* Copy a valid FXSAVE/XSAVE image to addr, without touching anything at or past end. */
static void put_image(u64 addr, u64 end) {
  __asm__ volatile("fxsave %0" : "=m"(fximage));
  for(u64 i=0; i<512 && addr+i<end; i++) ((volatile unsigned char*)addr)[i]=fximage[i];
}
static void efault(i64 ret) { if(ret!=-14) quit(4); put("EFAULT\n",7); quit(0); }
static u64 cell=0x123456789abcdef0;
#define SITE "leaq 1f(%%rip), %%r11; movq %%r11, %0; 1: "
#define RUN(insn, ...) __asm__ volatile(SITE insn : "=m"(expect_rip) : "a"(addr) : "r11", "memory", ##__VA_ARGS__)
void main_(u64 argc, char **argv) {
  if(argc<3) quit(2);
  const char *mode=argv[1]; u64 addr=parse(argv[2]);
  u64 ss[3]={(u64)altstack,0,sizeof altstack};
  if(call4(131,(i64)ss,0,0,0)) quit(3);
  struct action sa={(u64)fault,0x0c000004,(u64)restore,0};
  if(call4(13,11,(i64)&sa,0,8) || call4(13,7,(i64)&sa,0,8)) quit(3);
  if(eq(mode,"self")) addr=(u64)&cell;
  if(eq(mode,"read")||eq(mode,"self")) { RUN("movq (%%rax),%%rdx", "rdx"); }
  else if(eq(mode,"write")) { RUN("movq $7,(%%rax)"); }
  else if(eq(mode,"index")) { __asm__ volatile(SITE "movq 32(%%rax,%%rdx,8),%%rdx" : "=m"(expect_rip) : "a"(addr-56), "d"(3) : "r11","memory"); }
  else if(eq(mode,"negative")) { __asm__ volatile(SITE "movq -32(%%rax),%%rdx" : "=m"(expect_rip) : "a"(addr+32) : "rdx","r11","memory"); }
  else if(eq(mode,"vector")) { RUN("movdqu (%%rax),%%xmm0", "xmm0"); }
  else if(eq(mode,"atomic")) { RUN("lock addq $1,(%%rax)", "cc"); }
  else if(eq(mode,"cas16")) { __asm__ volatile(SITE "lock cmpxchg16b (%%rdi)" : "=m"(expect_rip) : "D"(addr), "a"(0),"d"(0),"b"(1),"c"(1) : "r11","memory","cc"); }
  else if(eq(mode,"nt")) { RUN("movntdq %%xmm0,(%%rax)", "xmm0"); }
  else if(eq(mode,"movs_cross")||eq(mode,"stos_cross")) {
    register i64 r10 __asm__("r10")=0x32;
    register i64 r8 __asm__("r8")=-1;
    register i64 r9 __asm__("r9")=0;
    i64 mapped;
    __asm__ volatile("syscall":"=a"(mapped):"a"(9),"D"(addr-16384),"S"(16384),"d"(3),"r"(r10),"r"(r8),"r"(r9):"rcx","r11","memory");
    if((u64)mapped!=addr-16384) quit(5);
    u64 count=8,src=addr-4,dst=(u64)copybuf;
    if(eq(mode,"movs_cross")) __asm__ volatile(SITE "rep movsb":"=m"(expect_rip),"+S"(src),"+D"(dst),"+c"(count)::"r11","memory");
    else {dst=addr-4; __asm__ volatile(SITE "rep stosb":"=m"(expect_rip),"+D"(dst),"+c"(count):"a"(1):"r11","memory");}
  }
  else if(eq(mode,"movs_huge")) { u64 dst=(u64)&cell,count=1UL<<63; __asm__ volatile(SITE "rep movsb":"=m"(expect_rip),"+S"(addr),"+D"(dst),"+c"(count)::"r11","memory"); }
  else if(eq(mode,"movs_back")) { u64 dst=(u64)&cell,count=1; __asm__ volatile("std; " SITE "rep movsb; cld":"=m"(expect_rip),"+S"(addr),"+D"(dst),"+c"(count)::"r11","memory","cc"); }
  else if(eq(mode,"movs")||eq(mode,"movs0")) { u64 dst=(u64)&cell, count=eq(mode,"movs0")?0:1; __asm__ volatile(SITE "rep movsb" : "=m"(expect_rip), "+S"(addr),"+D"(dst),"+c"(count) : : "r11","memory"); }
  else if(eq(mode,"stos")||eq(mode,"stos0")) { u64 count=eq(mode,"stos0")?0:1; __asm__ volatile(SITE "rep stosb" : "=m"(expect_rip),"+D"(addr),"+c"(count) : "a"(1) : "r11","memory"); }
  else if(eq(mode,"masked0")||eq(mode,"masked")) { if(eq(mode,"masked0")) __asm__ volatile("vpxor %xmm1,%xmm1,%xmm1"); else __asm__ volatile("vpcmpeqd %xmm1,%xmm1,%xmm1"); RUN("vpmaskmovd (%%rax),%%xmm1,%%xmm0","xmm0","xmm1"); }
  else if(eq(mode,"push")) { __asm__ volatile("movq %%rsp,%%r10; movq %%rax,%%rsp; " SITE "pushq %%rdx; movq %%r10,%%rsp" : "=m"(expect_rip) : "a"(addr+8) : "r10","r11","memory"); }
  else if(eq(mode,"pop")) { __asm__ volatile("movq %%rsp,%%r10; movq %%rax,%%rsp; " SITE "popq %%rdx; movq %%r10,%%rsp" : "=m"(expect_rip) : "a"(addr) : "r10","r11","rdx","memory"); }
  else if(eq(mode,"fetch")) { RUN("jmp *%%rax"); }
  else if(eq(mode,"syscall")) { efault(call4(1,1,addr,8,0)); }
  else if(eq(mode,"futex")) { efault(call4(202,addr&~3UL,128,0,0)); }                  /* FUTEX_WAIT_PRIVATE, aligned word */
  else if(eq(mode,"futex_timeout")) { efault(call4(202,(i64)&futexword,128,0,addr)); }  /* bad timeout pointer */
  else if(eq(mode,"sigaction")) { efault(call4(13,10,addr,0,8)); }                      /* bad act */
  else if(eq(mode,"sigaction_old")) { efault(call4(13,10,0,addr,8)); }                  /* bad oldact */
  /* Fixed-offset state areas: the base is inside the window, later fields are not. */
  else if(eq(mode,"fxsave")) { map_tail(addr); RUN("fxsave (%%rax)"); }
  else if(eq(mode,"fxrstor")) { map_tail(addr); put_image(addr,(addr|0x3fff)+1); RUN("fxrstor (%%rax)"); }
  else if(eq(mode,"xsave")||eq(mode,"xsave_fit")) { map_tail(addr); __asm__ volatile("movl $3,%%eax; " SITE "xsave (%%rdi)" : "=m"(expect_rip) : "D"(addr), "d"(0) : "rax","r11","memory"); }
  else if(eq(mode,"xrstor")) { map_tail(addr); put_image(addr,(addr|0x3fff)+1); __asm__ volatile("movl $3,%%eax; " SITE "xrstor (%%rdi)" : "=m"(expect_rip) : "D"(addr), "d"(0) : "rax","r11","memory"); }
  else if(eq(mode,"fnsave")||eq(mode,"fnsave_fit")) { map_tail(addr); RUN("fnsave (%%rax)"); }
  else if(eq(mode,"frstor")) { map_tail(addr); RUN("frstor (%%rax)"); }
  else if(eq(mode,"fnstenv")) { map_tail(addr); RUN("fnstenv (%%rax)"); }
  else if(eq(mode,"fxsave_fit")) { map_tail(addr); RUN("fxsave (%%rax)"); }
  /* Segment selector (argument) past the descriptor table, loaded into ES. */
  else if(eq(mode,"selector")) { __asm__ volatile(SITE "movw %%dx,%%es" : "=m"(expect_rip) : "d"(addr) : "r11","memory"); }
  /* Same selector as the CS of an IRETQ frame (SS __USER_DS, current RSP and RFLAGS, RIP = next instruction).
     CS is reloaded from the table without the MOV Sreg validation: #GP(selector) at the IRETQ. */
  else if(eq(mode,"selector_iret")) { __asm__ volatile("movq %%rsp,%%rcx; pushq $0x2b; pushq %%rcx; pushfq; pushq %%rdx; "
      "leaq 2f(%%rip),%%rcx; pushq %%rcx; " SITE "iretq; 2: " : "=m"(expect_rip) : "d"(addr) : "rcx","r11","memory","cc"); }
  else quit(2);
  put("ACCESS\n",7); quit(0);
}
__asm__(".text\n.globl _start\n_start:\nxor %ebp,%ebp\nmov (%rsp),%rdi\nlea 8(%rsp),%rsi\nand $-16,%rsp\ncall main_\nud2\n");
