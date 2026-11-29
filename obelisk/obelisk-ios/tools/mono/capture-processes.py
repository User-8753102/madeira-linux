#!/usr/bin/env python3
"""Capture native process topology without recording arguments or environment.
Use an LKD_PROCESS_AUDIT build to identify transient forks and guest executable names.
"""
import argparse,json,os,re,signal,subprocess,time
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--output',required=True);p.add_argument('--seconds',type=float,default=20);p.add_argument('--interval',type=float,default=.05);p.add_argument('--max-engines',type=int,default=20);p.add_argument('--root-pid',type=int);p.add_argument('--audit-log');p.add_argument('command',nargs=argparse.REMAINDER);a=p.parse_args()
out=Path(a.output);out.mkdir(parents=True,exist_ok=True);cmd=a.command
if cmd and cmd[0]=='--':cmd=cmd[1:]
child=None;files=[]
if cmd:
 stdout=(out/'stdout.txt').open('w');stderr=(out/'stderr.txt').open('w');files=[stdout,stderr]
 child=subprocess.Popen(cmd,stdout=stdout,stderr=stderr);root=child.pid
else:
 if not a.root_pid:p.error('supply --root-pid or a supervised command after --')
 root=a.root_pid
known={root};rows=[];start=time.monotonic();stop_reason='duration';peak=0
while time.monotonic()-start<a.seconds:
 audit=Path(a.audit_log) if a.audit_log else (out/'stderr.txt')
 if audit.exists():
  known.update(int(x) for x in re.findall(r'process-audit host-fork .*?child_host=(\d+)',audit.read_text(errors='replace')))
 text=subprocess.check_output(['ps','-axo','pid=,ppid=,comm='],text=True);processes={}
 for line in text.splitlines():
  fields=line.strip().split(None,2)
  if len(fields)==3:processes[int(fields[0])]=(int(fields[1]),fields[2])
 changed=True
 while changed:
  changed=False
  for pid,(ppid,name) in processes.items():
   if ppid in known and pid not in known:known.add(pid);changed=True
 current=[dict(pid=pid,ppid=ppid,executable=name) for pid,(ppid,name) in processes.items() if pid in known]
 engines=sum(Path(x['executable']).name=='fexdarwin-run' for x in current);peak=max(peak,engines)
 rows.append(dict(seconds=round(time.monotonic()-start,4),processes=current,engines=engines))
 if child and child.poll() is not None:stop_reason='command exited';break
 if engines>a.max_engines:
  stop_reason='process safety cap';
  if child:child.terminate()
  break
 time.sleep(a.interval)
if child and child.poll() is None:
 child.terminate()
 try:child.wait(timeout=3)
 except subprocess.TimeoutExpired:child.kill();child.wait()
for f in files:f.close()
result=dict(root_pid=root,interval_seconds=a.interval,stop_reason=stop_reason,exit=child.returncode if child else None,peak_sampled_engines=peak,observed_pids=sorted(known),samples=rows)
(out/'processes.json').write_text(json.dumps(result,indent=2)+'\n')
print(json.dumps({k:v for k,v in result.items() if k!='samples'},indent=2))
