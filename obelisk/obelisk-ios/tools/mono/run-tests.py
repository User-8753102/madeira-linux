#!/usr/bin/env python3
import argparse,json,os,re,subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--engine',required=True);p.add_argument('--source',required=True);p.add_argument('--root',required=True);p.add_argument('--bins',required=True);p.add_argument('--output',required=True);a=p.parse_args()
out=Path(a.output);out.mkdir(parents=True,exist_ok=True)
env=dict(os.environ,FEXDARWIN_LKD='1',FEXDARWIN_ROOT=a.root,FEXDARWIN_ROOT_RO='1',FEXDARWIN_BIND='/mono='+str(Path(a.bins).resolve())+':ro',FEXDARWIN_GUEST_BASE='0x10000000000')
rows=[]
for mode,want in [('exec',0),('shared',0),('posix-spawn-clone',0),('vfork',0),('vfork-failure',0),('vfork-bad-image',0),('attack',0),('unsupported',0),('orphan',23),('failure',0)]:
 args=[] if mode=='exec' else [mode]
 runenv=dict(env)
 if mode=='failure':runenv['FEXDARWIN_MONO_TEST_FAIL_SPAWN']='1'
 r=subprocess.run([str(Path(a.source)/'fexdarwin/scripts/run-with-timeout.sh'),'15',a.engine,'/mono/fork-exec']+args,env=runenv,text=True,stdout=subprocess.PIPE,stderr=subprocess.PIPE,timeout=20)
 (out/(mode+'-stdout.txt')).write_text(r.stdout);(out/(mode+'-stderr.txt')).write_text(r.stderr)
 identities=re.findall(r'(PARENT|CHILD|EXEC) guest=(\d+) host=(\d+)',r.stdout)
 hosts={x[2] for x in identities};guests={x[1] for x in identities}
 good=r.returncode==want and len(hosts)==1
 if mode=='unsupported':good &= 'ENOSYS' in r.stdout
 elif mode=='failure':good &= 'preserves parent mm' in r.stdout
 else:good &= len(guests)==2 and 'CHILD' in r.stdout
 if mode in ('exec','orphan','shared','vfork','posix-spawn-clone'):
  by_label={label:pid for label,pid,_ in identities}
  good &= 'EXEC' in by_label and by_label.get('CHILD')==by_label.get('EXEC')
 if mode in ('shared','vfork','vfork-failure','vfork-bad-image','posix-spawn-clone'):good &= 'shared writes survive' in r.stdout and 'shutdown live_windows=0' in r.stderr
 if mode=='attack':good &= 'base=0x10400000000 size=0x400000000' in r.stderr and 'cross-window SIGSEGV' in r.stdout
 rows.append(dict(mode=mode,exit=r.returncode,expected_exit=want,passed=bool(good),identities=identities));print(mode,'PASS' if good else 'FAIL',r.returncode,flush=True)
(out/'tests.json').write_text(json.dumps(rows,indent=2)+'\n')
raise SystemExit(not all(x['passed'] for x in rows))
