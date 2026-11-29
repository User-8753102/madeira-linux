/* SPDX-License-Identifier: MIT */
/* obmem : coût des défauts de page vus par l'invité (15 nov. 2026).
 *   obmem anon   : 512 blocs mmap de 512 Kio (sous le seuil swap de LKD), 5 passes de lecture-écriture par page de 4 Kio
 *   obmem swap   : un bloc mmap de 256 Mio (au-dessus du seuil : fichier swap), mêmes 5 passes
 *   obmem cycle  : 20 000 fois mmap 256 Kio, toucher chaque page, munmap
 *   obmem pression : 80 blocs de 64 Mio (5 Gio, fichier swap), 1er accès puis 3 passes sur le tout
 * Une ligne par passe : « mode passe ns ». */
typedef unsigned long u64; typedef long i64;
static i64 sys6(i64 n,i64 a,i64 b,i64 c,i64 d,i64 e,i64 f){i64 r;register i64 r10 __asm__("r10")=d,r8 __asm__("r8")=e,r9 __asm__("r9")=f;__asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c),"r"(r10),"r"(r8),"r"(r9):"rcx","r11","memory");return r;}
static void wr(const char*s,u64 n){sys6(1,1,(i64)s,n,0,0,0);}
static u64 sl(const char*s){u64 n=0;while(s[n])n++;return n;}
static void num(u64 x){char b[24];unsigned i=24;do{b[--i]='0'+x%10;x/=10;}while(x);wr(b+i,24-i);}
static u64 now(void){i64 t[2];sys6(228,1,(i64)t,0,0,0,0);return t[0]*1000000000UL+t[1];}
static void *map(u64 n){return (void*)sys6(9,0,n,3,0x22,-1,0);}
static void line(const char*m,u64 p,u64 ns){wr(m,sl(m));wr(" ",1);num(p);wr(" ",1);num(ns);wr("\n",1);}
static void pass(const char*m,char**blk,u64 nb,u64 bs){
 for(u64 p=0;p<5;p++){u64 b=now();for(u64 i=0;i<nb;i++)for(u64 o=0;o<bs;o+=4096){volatile u64*q=(u64*)(blk[i]+o);*q=*q+1;}line(m,p,now()-b);}
}
void main_(u64 argc,char**argv){
 char m=argc>1?argv[1][0]:'a';
 static char*blk[512];
 if(m=='a'){for(int i=0;i<512;i++)blk[i]=map(512*1024);pass("anon",blk,512,512*1024);}
 else if(m=='s'){blk[0]=map(256UL<<20);pass("swap",blk,1,256UL<<20);}
 else if(m=='p'){for(int i=0;i<80;i++)blk[i]=map(64UL<<20);u64 b=now();for(int i=0;i<80;i++)for(u64 o=0;o<(64UL<<20);o+=4096)blk[i][o]=1;line("pression-1er",0,now()-b);
   for(u64 p=0;p<3;p++){b=now();for(int i=0;i<80;i++)for(u64 o=0;o<(64UL<<20);o+=4096){volatile char*q=blk[i]+o;*q=*q+1;}line("pression",p,now()-b);}}
 else {u64 b=now();for(int i=0;i<20000;i++){char*p=map(256*1024);for(u64 o=0;o<256*1024;o+=4096)p[o]=1;sys6(11,(i64)p,256*1024,0,0,0,0);}line("cycle",0,now()-b);}
 sys6(231,0,0,0,0,0,0);
}
__asm__(".text\n.globl _start\n_start:\nxor %ebp,%ebp\nmov (%rsp),%rdi\nlea 8(%rsp),%rsi\nand $-16,%rsp\ncall main_\nud2\n");
