#!/usr/bin/env python3
"""Inventory code occurrences of process primitives at pinned source revisions.
Comments and string literals are excluded. C wrapper declarations are retained for review.
External dependency repositories are outside the scan; tests/tools are classified separately.
"""
import argparse,json,re,subprocess
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('--source',required=True);p.add_argument('--output',required=True);a=p.parse_args()
primitives=r'fork|vfork|execve|execveat|fexecve|execv|execvp|execvpe|execl|execle|execlp|posix_spawn|posix_spawnp|clone|clone3|task_create|system|popen'
lex=re.compile(r'"(?:\\.|[^"\\])*"|\'(?:\\.|[^\'\\])*\'|/\*.*?\*/|//[^\n]*',re.S)
rows=[]
for sub,revision in [('', '9a210e623bc38a67904b36a040304d0ae9ff72f2'),('fex','fa0eef3cb385763d253d92281f3bb0c2056d96eb')]:
 root=Path(a.source)/sub
 paths=subprocess.check_output(['git','-C',str(root),'ls-tree','-r','--name-only',revision],text=True).splitlines()
 for path in paths:
  if Path(path).suffix not in ['.c','.cpp','.cc','.h','.hpp','.m','.mm','.S','.py','.sh','.pl']:continue
  if path.startswith(('External/','Source/Common/cpp-optparse/')):continue
  raw=subprocess.check_output(['git','-C',str(root),'show',revision+':'+path],text=True,errors='replace')
  if Path(path).suffix in ['.py','.sh','.pl']:
   text='\n'.join(l.split('#',1)[0] for l in raw.splitlines())
   pattern=re.compile(r'\b(?:'+primitives+r')\s*\(|\b(?:subprocess\.(?:Popen|run|call|check_call|check_output)|os\.(?:fork|exec\w*|posix_spawn))\s*\(')
  else:
   text=lex.sub(lambda m:'\n'*m[0].count('\n'),raw)
   pattern=re.compile(r'\b('+primitives+r')\s*\(|\bsyscall\s*\(\s*(?:(?:SYS|__NR)_(?:clone|fork|vfork|exec\w*)|SYSCALL_DEF\s*\(\s*(?:clone|clone3|fork|vfork|exec\w*))')
  for match in pattern.finditer(text):
   line=text.count('\n',0,match.start())+1;full=(sub+'/' if sub else '')+path
   category='Darwin runtime'
   if '/tests/' in '/'+path or path.startswith(('tests/','unittests/')):category='test'
   elif sub=='fex' and path.startswith('Source/'):category='FEX Linux frontend/tools (excluded on Darwin)'
   elif Path(path).suffix in ['.py','.sh','.pl'] or path.startswith('tools/'):category='development/build/supervision tool'
   elif Path(path).suffix in ['.h','.hpp']:category='header/declaration to review'
   rows.append(dict(repository='Zagrios/FEX' if sub else 'Zagrios/voile-lkd',revision=revision,path=full,line=line,primitive=match[0].strip(),category=category,source_line=raw.splitlines()[line-1].strip()))
Path(a.output).write_text(json.dumps(rows,indent=2)+'\n')
for row in rows:
 if row['category'] not in ['test','header/declaration to review']:print(row['category'],row['path']+':'+str(row['line']),row['source_line'])
