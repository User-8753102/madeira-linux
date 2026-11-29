#!/usr/bin/env python3
"""Compare signal semantics, normalizing ELF layout and the boot-specific dyld target."""
import argparse,json
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--native',required=True);p.add_argument('--fex',required=True);p.add_argument('--output',required=True);p.add_argument('--runner-la57',action='store_true');a=p.parse_args()
def normalized(row):
 fields=row['stdout'].split()
 if fields and fields[0]=='FAULT':
  sig,code,addr,trap,err,rip,site=map(lambda x:int(x,16),fields[1:])
  target=int(row['address'],16)
  # Each side has its own window end (FEX: small diagnostic window; native: fixed address).
  end=int(row['end'],16) if 'end' in row else None
  # An access crossing the end may report any byte of its faulting part (see run-probes.py).
  past_end=row['case']=='tail' and end is not None and end<=addr<end+0x400
  where='input' if addr==target else ('past_end' if past_end else ('zero' if addr==0 else hex(addr)))
  return dict(exit=row['exit'],signal=sig,code=code,address=where,trap=trap,error=err,rip='site' if rip==site else ('target' if rip==target else hex(rip)))
 return dict(exit=row['exit'],stdout=row['stdout'])
native=json.loads(Path(a.native).read_text());fex=json.loads(Path(a.fex).read_text());actual={(r['case'],r['mode']):r for r in fex['results']};rows=[];skipped=[]
for row in native['results']:
 key=(row['case'],row['mode']);expected=normalized(row)
 # A case missing from the FEX capture fails: the capture predates the case.
 observed=normalized(actual[key]) if key in actual else 'missing'
 comparison=dict(case=key[0],mode=key[1],native=expected,fex=observed)
 # A page fault at the input proves this address is canonical on this runner.
 if (a.runner_la57 and key[0]=='noncanonical' and isinstance(observed,dict)
     and (expected.get('signal'),expected.get('code'),expected.get('trap'),expected.get('address'))==(11,1,14,'input')
     and (observed.get('signal'),observed.get('code'),observed.get('trap'),observed.get('address'))
     == ((7,128,12,'zero') if key[1] in ('push','pop') else (11,128,13,'zero'))):
  skipped.append(dict(comparison,reason='LA57: native input is canonical'))
  continue
 rows.append(dict(comparison,passed=observed==expected))
result=dict(compared=len(rows),passed=sum(r['passed'] for r in rows),results=rows)
if a.runner_la57:result['skipped']=skipped
Path(a.output).write_text(json.dumps(result,indent=2)+'\n')
print(f"Oracle comparison: {result['passed']}/{result['compared']}")
if skipped:print(f'Skipped on LA57: {len(skipped)}')
for r in rows:
 if not r['passed']:print(r)
raise SystemExit(result['passed']!=result['compared'])
