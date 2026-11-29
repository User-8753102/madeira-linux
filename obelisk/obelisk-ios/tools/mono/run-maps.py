#!/usr/bin/env python3
import argparse,os,re,subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--engine',required=True);p.add_argument('--source',required=True);p.add_argument('--root',required=True);p.add_argument('--bins',required=True);p.add_argument('--size',required=True);p.add_argument('--output',required=True);a=p.parse_args()
out=Path(a.output);out.mkdir(parents=True,exist_ok=True)
env=dict(os.environ,FEXDARWIN_LKD='1',FEXDARWIN_ROOT=a.root,FEXDARWIN_ROOT_RO='1',FEXDARWIN_BIND='/mono='+str(Path(a.bins).resolve())+':ro',FEXDARWIN_GUEST_BASE='0x10000000000')
with (out/'stderr.txt').open('w') as stderr:
 proc=subprocess.Popen([str(Path(a.source)/'fexdarwin/scripts/run-with-timeout.sh'),'15',a.engine,'/mono/maps-hold'],env=env,text=True,stdout=subprocess.PIPE,stderr=stderr)
 try:
  lines=[]
  for line in proc.stdout:
   lines.append(line)
   if line.strip()=='READY':break
  text=''.join(lines);match=re.search(r'^HOST (\d+)',text,re.M)
  if not match:raise RuntimeError('Guest maps witness did not report its host pid')
  (out/'guest-maps.txt').write_text(text)
  vm=subprocess.run(['vmmap','-wide',match[1]],text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=10,check=True)
  (out/'host-vmmap.txt').write_text(vm.stdout)
  subprocess.run(['python3',str(Path(__file__).with_name('compare-maps.py')),str(out/'guest-maps.txt'),str(out/'host-vmmap.txt'),'--base','0x10000000000','--size',a.size,'--output',str(out/'comparison.json')],check=True)
 finally:
  if proc.poll() is None:proc.terminate()
  proc.wait(timeout=3)
