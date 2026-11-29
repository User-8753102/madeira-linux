/* SPDX-License-Identifier: MIT. Freestanding Linux x86-64 process witness. */
typedef unsigned long u64; typedef long i64;
static i64 sys4(i64 n,i64 a,i64 b,i64 c,i64 d) { register i64 r10 __asm__("r10")=d;i64 r;__asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c),"r"(r10):"rcx","r11","memory");return r; }
static void out(const char *s,u64 n) {sys4(1,1,(i64)s,n,0);}
static void end(int n) {sys4(231,n,0,0,0);__builtin_unreachable();}
static volatile u64 cell=7;
static void number(u64 n) {char s[24];int i=24;do{s[--i]='0'+n%10;n/=10;}while(n);out(s+i,24-i);}
static void identity(const char *label,u64 len) {
 out(label,len);out(" guest=",7);number(sys4(39,0,0,0,0));out(" host=",6);
 char b[32];i64 fd=sys4(257,-100,(i64)"/proc/self/lkd_host_pid",0,0);if(fd<0)end(10);
 i64 n=sys4(0,fd,(i64)b,sizeof b,0);if(n<=0)end(11);out(b,n);sys4(3,fd,0,0,0);
}
static _Alignas(16) char child_stack[16384];
static volatile int fail_exec;

/* The raw clone child starts at the same RIP with a different RSP. */
extern i64 clone_shared(i64 flags, void *stack);
__asm__(".text\n.globl clone_shared\nclone_shared:\n"
        "mov $56,%eax\nxor %edx,%edx\nxor %r10d,%r10d\nxor %r8d,%r8d\nsyscall\n"
        "test %rax,%rax\njz 1f\nret\n1: call shared_child\nud2\n");

__attribute__((used, noreturn)) static void shared_child(void) {
 identity("CHILD",5);
 cell=99;
 char *args[]={"/mono/fork-exec","exec",0};char *env[]={0};
 if(fail_exec==1) {
  if(sys4(59,(i64)"/mono/does-not-exist",(i64)args,(i64)env,0)!=-2)end(25);
  cell=101;
  end(38);
 }
 const char *path=fail_exec==2 ? "/mono/truncated-elf" : args[0];
 sys4(59,(i64)path,(i64)args,(i64)env,0);
 end(26);
 __builtin_unreachable();
}

void main_(u64 argc,char **argv) {
 if(argc>1 && argv[1][0]=='e') {
  if(cell!=7)end(30);
  cell=123;
  identity("EXEC",4);end(37);
 }
 identity("PARENT",6);
 if(argc>1 && argv[1][0]=='u') {
  /* VM sharing with shared fd tables remains outside this backend's contract. */
  if(sys4(56,0x100|0x400|17,0,0,0)!=-38)end(18);
  out("PASS unsupported clone flags return ENOSYS\n",sizeof("PASS unsupported clone flags return ENOSYS\n")-1);
  end(0);
 }
 if(argc>1 && (argv[1][0]=='v' || argv[1][0]=='s' || argv[1][0]=='p')) {
  int vfork=argv[1][0]!='s';
  int fail=0;
  if(argv[1][0]=='v' && argv[1][5]=='-')fail=argv[1][6]=='b' ? 2 : 1;
  fail_exec=fail;
  i64 child;
  if(argv[1][0]=='v') {
   child=sys4(58,0,0,0,0);
   if(child==0)shared_child();
  } else {
   child=clone_shared(0x100|17|(vfork ? 0x4000 : 0),child_stack+sizeof child_stack);
  }
  if(child<0)end(24);
  if(vfork && cell!=(fail==1 ? 101 : 99))end(27);
  int status=0;
  int expected=fail==2 ? 11 : (fail==1 ? 38 : 37)<<8;
  if(sys4(61,child,(i64)&status,0,0)!=child || status!=expected)end(28);
  if(cell!=(fail==1 ? 101 : 99))end(29);
  out("PASS shared writes survive exec or exit\n",sizeof("PASS shared writes survive exec or exit\n")-1);
  end(0);
 }
 i64 child=sys4(57,0,0,0,0);
 if(argc>1 && argv[1][0]=='f') {
  if(child!=-11 || cell!=7)end(19);
  cell=55;if(cell!=55)end(20);
  out("PASS failed spawn preserves parent mm\n",sizeof("PASS failed spawn preserves parent mm\n")-1);end(0);
 }
 if(child<0)end(12);
 if(child==0) {
  if(argc>1 && argv[1][0]=='o') {i64 ts[2]={0,100000000};sys4(35,(i64)ts,0,0,0);}
  cell=99;
  if(cell!=99)end(17);
  identity("CHILD",5);
  if(argc>1 && argv[1][0]=='a') {
   /* The first child's window is adjacent to the parent's in this controlled run.
    * Host harness verifies that placement before accepting this attack test. */
   __asm__ volatile("movq (%0),%%rax"::"r"((u64)&cell-(16UL<<30)):"rax","memory");
   end(13);
  }
  char *args[]={"/mono/fork-exec","exec",0};char *env[]={0};
  sys4(59,(i64)args[0],(i64)args,(i64)env,0);end(14);
 }
 if(argc>1 && argv[1][0]=='o')end(23);
 int status=0;i64 waited=sys4(61,child,(i64)&status,0,0);
 if(waited!=child || cell!=7)end(15);
 int expected=argc>1 && argv[1][0]=='a' ? 11 : 37<<8;
 if(status!=expected) {out("BAD STATUS ",11);number(status);out("\n",1);end(16);}
 out("PASS fork private memory + wait",sizeof("PASS fork private memory + wait")-1);
 if(expected==11)out(" + cross-window SIGSEGV\n",23);else out(" + exec status 37\n",sizeof(" + exec status 37\n")-1);
 end(0);
}
__asm__(".text\n.globl _start\n_start:\nxor %ebp,%ebp\nmov (%rsp),%rdi\nlea 8(%rsp),%rsi\nand $-16,%rsp\ncall main_\nud2\n");
