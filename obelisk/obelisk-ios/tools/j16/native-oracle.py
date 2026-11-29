#!/usr/bin/env python3
"""Collect raw signal metadata on an independent Linux x86-64 kernel."""
import argparse,json,platform,subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--bins',required=True);p.add_argument('--output',required=True);a=p.parse_args()
assert platform.system()=='Linux' and platform.machine()=='x86_64'
size=0x7efffe000000
addresses={'edge':size,'above':size+0x1000,'noncanonical':0x900000000000,'kernel':0xffff800000000000,'wrap_zero':0xffffff0000000000,'wrap_shared_cache':0xffffff0182279000,'max':0xffffffffffffffff}
# Same offsets as run-probes.py: the first field past the end starts at the end.
tail={'fxsave':256,'fxrstor':256,'xsave':512,'xrstor':512,'fnsave':28,'frstor':28,'fnstenv':16}
fit={'fxsave_fit':512,'fnsave_fit':108,'xsave_fit':576}
cases=[(name,mode,addr) for name,addr in addresses.items() for mode in
       ('read','write','index','negative','vector','atomic','movs','movs_huge','movs_back','stos','push','pop','fetch','masked',
        'syscall','futex','futex_timeout','sigaction','sigaction_old')]
# The page below size is mapped by the probe, the one at size is not mapped on this kernel.
cases+=[('tail',mode,size-back) for mode,back in tail.items()]+[('fit',mode,size-back) for mode,back in fit.items()]
cases+=[('selector','selector',0xfffb),('selector_near','selector',(33<<3)|3),('selector_iret','selector_iret',0xfffb)]
rows=[]
for name,mode,addr in cases:
  r=subprocess.run([str(Path(a.bins).resolve()/'probe'),mode,hex(addr)],stdout=subprocess.PIPE,stderr=subprocess.PIPE,text=True,timeout=5)
  rows.append(dict(case=name,mode=mode,address=hex(addr),end=hex(size),exit=r.returncode,stdout=r.stdout,stderr=r.stderr))
result=dict(platform=platform.platform(),cpuinfo=Path('/proc/cpuinfo').read_text().split('\n\n')[0],results=rows)
Path(a.output).write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps(result,indent=2))
