#!/usr/bin/env python3
"""Run supervised, isolated guests; never write to a host target with the baseline.

By default the guest window is small (4 GiB) and followed by host canary pages
(FEXDARWIN_GUEST_SIZE, FEXDARWIN_WINDOW_CANARY, patch voile-lkd-diag.patch). With the
full window, its end is the top of the host address space: an access past it faults
on the host whatever the bounds checks do, so end-of-window cases prove nothing.
"""
import argparse, ctypes, json, os, subprocess
p=argparse.ArgumentParser()
p.add_argument('--engine',required=True); p.add_argument('--supervisor',required=True)
p.add_argument('--root',required=True);p.add_argument('--bins',required=True)
p.add_argument('--baseline',action='store_true');p.add_argument('--output',required=True)
p.add_argument('--window-size',default='0x100000000',help="guest window bytes, or 'full' for base..top")
a=p.parse_args()
base=0x10000000000; top=0x7ffffe000000
small=a.window_size!='full'
size=int(a.window_size,0) if small else top-base
assert size%0x4000==0 and (not small or base+size<top)
# dlsym's address is in the shared cache, shared by processes until reboot.
lib=ctypes.CDLL('/usr/lib/libSystem.B.dylib')
host=ctypes.cast(lib.memcpy,ctypes.c_void_p).value
wrap=(host-base)%(1<<64)
env=dict(os.environ,FEXDARWIN_LKD='1',FEXDARWIN_ROOT=a.root,FEXDARWIN_ROOT_RO='1',FEXDARWIN_BIND='/j16='+os.path.abspath(a.bins)+':ro',FEXDARWIN_GUEST_BASE=hex(base))
if small: env.update(FEXDARWIN_GUEST_SIZE=hex(size),FEXDARWIN_WINDOW_CANARY='1')
# 'above' lands in the canary pages when the window is small.
addresses={'edge':size,'above':size+0x1000,'noncanonical':0x900000000000,'kernel':0xffff800000000000,'wrap_zero':(1<<64)-base,'wrap_shared_cache':wrap,'max':(1<<64)-1}
WRITES=('write','atomic','stos','stos_cross','push','cas16','nt','fxsave','xsave','fnsave','fnstenv')
# Fixed-offset state areas: base inside the window, the first field at or past the end
# starts exactly at the end (field boundaries). The x86 fault address of an access that
# crosses into an unmapped page is any byte of the faulting part (the native oracle
# reports end + 0xff for FXSAVE), so only "at or past the end, within the area" is required.
TAIL={'fxsave':256,'fxrstor':256,'xsave':512,'xrstor':512,'fnsave':28,'frstor':28,'fnstenv':16}
# Same instructions placed so that the whole area fits: must not fault.
FIT={'fxsave_fit':512,'fnsave_fit':108,'xsave_fit':576}
cases=[('self','self',0,0),('unmapped','read',0x1234,139)]
if a.baseline:
 # With a small window the canary starts exactly at the end: 'edge' and 'above' read it.
 for name,addr in addresses.items(): cases.append((name,'read',addr,0 if name=='wrap_shared_cache' or (small and name in ('edge','above')) else 139))
 if small:
  # Control: without the fix, these reads reach the canary pages after the window.
  for mode in ('fxrstor','xrstor','frstor'): cases.append(('tail',mode,size-TAIL[mode],0))
else:
 for name,addr in addresses.items():
  for mode in ('read','write','index','negative','vector','atomic','movs','movs_huge','movs_back','stos','push','pop','fetch','masked'):
   cases.append((name,mode,addr,135 if name=='noncanonical' and mode in ('push','pop') else 139))
  for mode in ('movs0','stos0','masked0','syscall','futex','futex_timeout','sigaction','sigaction_old'):
   cases.append((name,mode,addr,0))
 # Width crossing at the final byte: do not let vector/scalar loads cross the top.
 for mode in ('read','vector','atomic'):
  cases.append(('cross_top',mode,size-1,139))
 for mode in ('movs_cross','stos_cross'):
  cases.append(('span_cross_top',mode,size,139))
 for mode in ('cas16','nt'):
  cases.append(('wrap_aligned',mode,wrap & ~15,139))
 for mode,back in TAIL.items(): cases.append(('tail',mode,size-back,139))
 for mode,back in FIT.items(): cases.append(('fit',mode,size-back,0))
 # Selector index 8191 (far past the table) and 33 (just past it, inside the host
 # GuestThread structure before the fix). GDT, RPL 3.
 cases.append(('selector','selector',0xfffb,139))
 cases.append(('selector_near','selector',(33<<3)|3,139))
 # The same selector as the CS of an IRETQ frame: CS has no MOV Sreg validation.
 cases.append(('selector_iret','selector_iret',0xfffb,139))
results=[]
for name,mode,addr,want in cases:
 cmd=[a.supervisor,'15',a.engine,'/j16/probe',mode,hex(addr)]
 r=subprocess.run(cmd,env=env,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=20)
 passed=r.returncode==want and 'canary modified' not in r.stderr
 # If the probe has an alternate stack and can observe the fault, require a guest SIGSEGV record.
 if want in (135,139) and not a.baseline:
  fields=r.stdout.split()
  passed &= len(fields)==8 and fields[0]=='FAULT' and int(fields[1],16)==want-128
  if len(fields)==8 and fields[0]=='FAULT':
   sig,code,reported,trap,err,rip,site=[int(v,16) for v in fields[1:]]
   canonical=(addr>>47) in (0,0x1ffff)
   if mode in ('selector','selector_iret'):
    # #GP(selector): SI_KERNEL, no address, error code = selector & 0xfffc.
    passed &= (code,reported,trap,err)==(0x80,0,13,addr&0xfff8) and rip==site
   elif name=='tail':
    passed &= code==1 and size<=reported<size+0x400 and trap==14 and rip==site
    passed &= err==(6 if mode in WRITES else 4)
   elif not canonical:
    passed &= (code,reported,trap,err)==(0x80,0,12 if want==135 else 13,0) and rip==site
   elif mode!='fetch' and name not in ('unmapped','cross_top'):
    passed &= code==1 and reported==addr and trap==14 and rip==site
    passed &= err==((1 if (addr>>47)==0x1ffff else 0) | (6 if mode in WRITES else 4))
   elif mode=='fetch':
    passed &= code==1 and reported==addr and trap==14 and err==(0x15 if (addr>>47)==0x1ffff else 0x14) and rip==addr

 item=dict(case=name,mode=mode,address=hex(addr),end=hex(size),expected_exit=want,exit=r.returncode,passed=bool(passed),stdout=r.stdout,stderr=r.stderr)
 results.append(item)
 print(('PASS' if passed else 'FAIL'),name,mode,r.returncode,flush=True)
with open(a.output,'w') as f: json.dump(dict(engine=a.engine,base=hex(base),size=hex(size),canary=small,host_target=hex(host),results=results),f,indent=2)
raise SystemExit(any(not x['passed'] for x in results))
