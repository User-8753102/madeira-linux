#!/usr/bin/env python3
"""Paired AB/BA runs; guest CLOCK_MONOTONIC excludes process startup."""
import argparse,json,os,statistics,subprocess,platform
p=argparse.ArgumentParser();p.add_argument('--before',required=True);p.add_argument('--after',required=True);p.add_argument('--supervisor',required=True);p.add_argument('--root',required=True);p.add_argument('--bins',required=True);p.add_argument('--output',required=True);p.add_argument('--pairs',type=int,default=9);a=p.parse_args()
e=dict(os.environ,FEXDARWIN_LKD='1',FEXDARWIN_ROOT=a.root,FEXDARWIN_ROOT_RO='1',FEXDARWIN_BIND='/j16='+os.path.abspath(a.bins)+':ro',FEXDARWIN_GUEST_BASE='0x10000000000')
engines={'before':a.before,'after':a.after};rows=[]
modes={'load':('l',100000000),'store':('s',100000000),'arithmetic':('a',100000000),'copy':('c',65536000),'zero':('z',65536000)}
for mode in modes:
 for i in range(a.pairs+1):
  for label in (('before','after') if i%2==0 else ('after','before')):
   r=subprocess.run([a.supervisor,'30',engines[label],'/j16/bench',modes[mode][0]],env=e,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=35)
   if r.returncode: raise RuntimeError((mode,label,r.returncode,r.stderr))
   ns,checksum=map(int,r.stdout.split());rows.append(dict(mode=mode,pair=i,label=label,warmup=i==0,ns=ns,checksum=checksum));print(mode,i,label,ns,flush=True)
for mode in modes:
 if len({r['checksum'] for r in rows if r['mode']==mode}) != 1: raise RuntimeError('Checksum mismatch: '+mode)
summary={}
for mode in modes:
 vals={label:[x['ns'] for x in rows if x['mode']==mode and x['label']==label and not x['warmup']] for label in engines}
 med={k:statistics.median(v) for k,v in vals.items()};summary[mode]={'median_ns':med,'change_percent':(med['after']/med['before']-1)*100,'ns_per_iteration':{k:v/modes[mode][1] for k,v in med.items()},'min_max_ns':{k:[min(v),max(v)] for k,v in vals.items()}}
with open(a.output,'w') as f:json.dump(dict(host=platform.platform(),iterations={k:v[1] for k,v in modes.items()},pairs=a.pairs,rows=rows,summary=summary),f,indent=2)
print(json.dumps(summary,indent=2))
