typedef unsigned long u64; typedef long i64;
static i64 syscall3(i64 n,i64 a,i64 b,i64 c){i64 r;__asm__ volatile("syscall":"=a"(r):"a"(n),"D"(a),"S"(b),"d"(c):"rcx","r11","memory");return r;}
static void write_(const char*s,u64 n){syscall3(1,1,(i64)s,n);}
static void number(u64 x){char b[24];unsigned i=24;do{b[--i]='0'+x%10;x/=10;}while(x);write_(b+i,24-i);}
static u64 now(void){i64 t[2];syscall3(228,1,(i64)t,0);return t[0]*1000000000UL+t[1];}
typedef u64 (*fn)(u64);
__attribute__((noinline)) static u64 f0(u64 x){return x*3+1;}
__attribute__((noinline)) static u64 f1(u64 x){return x^(x>>3);}
__attribute__((noinline)) static u64 f2(u64 x){return x+7;}
__attribute__((noinline)) static u64 f3(u64 x){return x*5;}
static fn volatile table[4]={f0,f1,f2,f3};
__attribute__((noinline)) static u64 rec(u64 d,u64 x){return d?rec(d-1,x+d)+1:x;}
struct V{float a[4];};
static struct V arr[4096];
static u64 data[65536];
void main_(u64 argc,char**argv){
 char mode=argc>1?argv[1][0]:'i'; u64 sum=1,begin=now();
 if(mode=='i'){ for(u64 i=0;i<50000000;i++) sum=table[(sum^i)&3](sum); }
 else if(mode=='r'){ for(u64 i=0;i<2000000;i++) sum+=rec(16,i); }
 else if(mode=='m'){ for(u64 k=0;k<300;k++) for(u64 i=1;i<65536;i++) data[i]=data[i-1]+data[(i*7)&65535]+k; sum=data[100]; }
 else if(mode=='v'){ for(u64 k=0;k<3000;k++) for(int i=1;i<4096;i++) for(int j=0;j<4;j++) arr[i].a[j]=arr[i-1].a[j]*0.5f+arr[i].a[j]*0.25f+1.0f; sum=(u64)arr[100].a[1]; }
 u64 el=now()-begin; number(el); write_(" ",1); number(sum); write_("\n",1); syscall3(231,0,0,0);
}
__asm__(".text\n.globl _start\n_start:\nxor %ebp,%ebp\nmov (%rsp),%rdi\nlea 8(%rsp),%rsi\nand $-16,%rsp\ncall main_\nud2\n");
