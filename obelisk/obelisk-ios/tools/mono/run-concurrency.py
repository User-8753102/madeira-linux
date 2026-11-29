#!/usr/bin/env python3
import argparse,json,os,subprocess,tempfile,re
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--engine',required=True);p.add_argument('--source',required=True);p.add_argument('--root',required=True);p.add_argument('--bins',required=True);p.add_argument('--output',required=True);p.add_argument('--remote-code',action='store_true',help='include cross-domain code writes (requires the LKD slots patch)');a=p.parse_args()
out=Path(a.output);out.mkdir(parents=True,exist_ok=True);results=[]
with tempfile.TemporaryDirectory(prefix='mono-shared-') as scratch:
 env=dict(os.environ,FEXDARWIN_LKD='1',FEXDARWIN_ROOT=a.root,FEXDARWIN_ROOT_RO='1',FEXDARWIN_GUEST_BASE='0x10000000000',FEXDARWIN_BIND='/mono='+str(Path(a.bins).resolve())+':ro;/scratch='+scratch)
 modes=('threads','parallel','group','shared-anon','shared-file','shared-code','recycle','admission','kill')
 if a.remote_code: modes+=('remote-code',)
 for mode in modes:
  runenv=dict(env)
  if mode=='admission':runenv['FEXDARWIN_MONO_TEST_FAIL_SPAWN']='1'
  engine_args=['--trace'] if mode=='remote-code' else []
  r=subprocess.run([str(Path(a.source)/'fexdarwin/scripts/run-with-timeout.sh'),'40',a.engine,*engine_args,'/mono/concurrency',mode],env=runenv,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=45)
  (out/(mode+'-stdout.txt')).write_text(r.stdout);(out/(mode+'-stderr.txt')).write_text(r.stderr)
  created=re.findall(r'guest pid=\d+ host pid=(\d+) base=(0x[0-9a-f]+)(?: slots=(0x[0-9a-f]+))?',r.stderr)
  released=re.findall(r'released domain base=(0x[0-9a-f]+)(?: slots=(0x[0-9a-f]+))?',r.stderr)
  domains=[slots or base for base,slots in released]
  # Root and each child domain must be released before native exit; threads use one domain.
  expected={'recycle':41,'admission':41,'kill':13,'threads':1,'parallel':1}.get(mode,2)
  good=r.returncode==0 and r.stdout.startswith('PASS ') and len(released)==expected and '[mono] shutdown live_windows=0' in r.stderr
  if mode not in ('threads','parallel'):good &= len({x[0] for x in created})==1
  if mode=='remote-code':
   invalidated=re.findall(r'remote code invalidation domain=(0x[0-9a-f]+)',r.stderr)
   good &= len(created)==1 and bool(invalidated) and set(invalidated)=={created[0][2] or created[0][1]}
  results.append(dict(mode=mode,exit=r.returncode,passed=bool(good),created_children=len(created),released_domains=len(released),unique_window_bases=len(set(domains))))
  print(mode,'PASS' if good else 'FAIL',r.returncode,flush=True)
(out/'tests.json').write_text(json.dumps(results,indent=2)+'\n')
raise SystemExit(not all(x['passed'] for x in results))
