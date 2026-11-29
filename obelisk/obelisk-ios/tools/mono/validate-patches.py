#!/usr/bin/env python3
"""Apply both private patch layers to clean pinned archives and compare built files."""
import argparse,json,subprocess,tempfile
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--source',required=True);p.add_argument('--output',required=True);a=p.parse_args()
repo=Path(__file__).resolve().parents[2];source=Path(a.source).resolve();m=json.loads((repo/'patches/mono/manifest.json').read_text());count=0
with tempfile.TemporaryDirectory(prefix='mono-patch-check-') as work:
 for sub,rev,name in [('',m['voile_revision'],'voile-lkd.patch'),('fex',m['fex_revision'],'fex.patch')]:
  target=Path(work)/sub;target.mkdir(exist_ok=True)
  archive=subprocess.check_output(['git','-C',str(source/sub),'archive',rev])
  subprocess.run(['tar','-x','-C',str(target)],input=archive,check=True)
  for layer in ('j16','mono'):
   patch=repo/'patches'/layer/name
   subprocess.run(['git','apply','--check',str(patch)],cwd=target,check=True)
   subprocess.run(['git','apply',str(patch)],cwd=target,check=True)
   if layer=='j16' and sub:
    subprocess.run(['git','apply',str(repo/'slots/fex/fex-tranches.patch')],cwd=target,check=True)
   if layer=='j16' and not sub:
    subprocess.run(['git','apply',str(repo/'patches/j16/voile-lkd-diag.patch')],cwd=target,check=True)
  mono_patches=[repo/'patches/mono'/name]
  if sub:
   guard=repo/'patches/mono/fex-garde-domaine.patch'
   subprocess.run(['git','apply','--check',str(guard)],cwd=target,check=True)
   subprocess.run(['git','apply',str(guard)],cwd=target,check=True)
   mono_patches.append(guard)
  paths={line[6:] for patch in mono_patches for line in patch.read_text().splitlines() if line.startswith('+++ b/')}
  for path in sorted(paths):
   if (target/path).read_bytes()!=(source/sub/path).read_bytes():raise RuntimeError('Mismatch: '+sub+'/'+path)
   count+=1
result=dict(passed=True,compared_files=count,method='clean pinned archives; apply --check and apply J1.6, tranches then mono; byte comparison with compiled sources')
Path(a.output).write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result))
