/* SPDX-License-Identifier: MIT */
typedef unsigned long u64; typedef long i64;
static i64 syscall3(i64 n,i64 a,i64 b,i64 c) { i64 r; __asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c):"rcx","r11","memory"); return r; }
static void write_(const char*s,u64 n) { syscall3(1,1,(i64)s,n); }
static void number(u64 x) { char b[24]; unsigned i=24; do{b[--i]='0'+x%10;x/=10;}while(x); write_(b+i,24-i); }
static u64 now(void) { i64 t[2]; if(syscall3(228,1,(i64)t,0)) syscall3(231,2,0,0);return t[0]*1000000000UL+t[1]; }
static u64 data[8192] __attribute__((aligned(16384)));
static u64 dest[8192] __attribute__((aligned(16384)));
void main_(u64 argc,char**argv) {
 char mode=argc>1?argv[1][0]:'l'; const u64 n=100000000;
 for(u64 i=0;i<8192;i++) data[i]=(i+1)%8192;
 u64 begin=now(),sum=0,count=n;
 if(mode=='l') {
   __asm__ volatile("1: movq (%2,%0,8),%0; decq %1; jnz 1b":"+r"(sum),"+r"(count):"r"(data):"cc","memory");
 } else if(mode=='s') {
   u64 offset=0;
   __asm__ volatile("1: movq %1,(%3,%2); addq $8,%2; andq $65535,%2; decq %1; jnz 1b":"+r"(sum),"+r"(count),"+r"(offset):"r"(data):"cc","memory");
   sum=data[0];
 } else if(mode=='c' || mode=='z') {
   for(unsigned i=0;i<1000;i++) {
     u64 bytes=sizeof data; void *d=dest; const void *src=data;
     if(mode=='c') __asm__ volatile("rep movsb":"+D"(d),"+S"(src),"+c"(bytes)::"memory");
     else __asm__ volatile("rep stosb":"+D"(d),"+c"(bytes):"a"(0):"memory");
   }
   sum=dest[0];
 } else {
   __asm__ volatile("1: imulq $3,%0,%0; addq $1,%0; decq %1; jnz 1b":"+r"(sum),"+r"(count)::"cc");
 }
 u64 elapsed=now()-begin;number(elapsed);write_(" ",1);number(sum);write_("\n",1);syscall3(231,0,0,0);
}
__asm__(".text\n.globl _start\n_start:\nxor %ebp,%ebp\nmov (%rsp),%rdi\nlea 8(%rsp),%rsi\nand $-16,%rsp\ncall main_\nud2\n");
