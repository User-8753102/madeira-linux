/* SPDX-License-Identifier: MIT. Guest maps + host identity, then a bounded pause for vmmap. */
typedef unsigned long u64;typedef long i64;
static i64 s(i64 n,i64 a,i64 b,i64 c){i64 r;__asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c):"rcx","r11","memory");return r;}
static void file(const char *path){char b[4096];i64 fd=s(2,(i64)path,0,0),n;if(fd<0)s(231,2,0,0);while((n=s(0,fd,(i64)b,sizeof b))>0)s(1,1,(i64)b,n);s(3,fd,0,0);}
void main_(void){s(1,1,(i64)"HOST ",5);file("/proc/self/lkd_host_pid");file("/proc/self/maps");s(1,1,(i64)"READY\n",6);i64 ts[2]={8,0};s(35,(i64)ts,0,0);s(231,0,0,0);__builtin_unreachable();}
__asm__(".text\n.globl _start\n_start:\nand $-16,%rsp\ncall main_\nud2\n");
