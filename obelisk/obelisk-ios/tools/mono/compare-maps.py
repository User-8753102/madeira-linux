#!/usr/bin/env python3
"""J1.5 16-KiB host-page comparison, with an explicit per-domain upper bound.
Derived from tools/j15/compare_maps.py on phase1/protocole-eac-arm64.
"""
import argparse,json,re
from pathlib import Path
p=argparse.ArgumentParser();p.add_argument('guest');p.add_argument('host');p.add_argument('--base',type=lambda x:int(x,0),required=True);p.add_argument('--size',type=lambda x:int(x,0),required=True);p.add_argument('--output',required=True);a=p.parse_args()
guest=[];host=[];page=16384;top=a.base+a.size
for line in Path(a.guest).read_text().splitlines():
 m=re.match(r'([0-9a-f]+)-([0-9a-f]+) (\S+)',line)
 if m:guest.append((int(m[1],16)+a.base,int(m[2],16)+a.base,m[3]))
for line in Path(a.host).read_text().splitlines():
 m=re.search(r'\b([0-9a-f]{6,})-([0-9a-f]{6,})\s+\[.*?\]\s+(\S{3})/(\S{3})',line)
 if m:host.append((int(m[1],16),int(m[2],16),m[3]))
inside=[x for x in host if x[1]>a.base and x[0]<top];bad=[]
for start,end,prot in inside:
 if prot=='---':continue
 for x in range(max(start,a.base),min(end,top),page):
  if not any(gs//page*page<=x<(ge+page-1)//page*page for gs,ge,_ in guest):bad.append(hex(x))
missing=[hex(gs) for gs,ge,_ in guest if any(not any(hs<=x<he for hs,he,_ in inside) for x in range(gs//page*page,(ge+page-1)//page*page,page))]
result=dict(base=hex(a.base),size=hex(a.size),guest_vmas=len(guest),host_regions=len(host),host_regions_in_window=len(inside),unlisted_host_pages=bad,guest_vmas_without_host_region=missing)
Path(a.output).write_text(json.dumps(result,indent=2)+'\n');print(json.dumps(result,indent=2))
raise SystemExit(not guest or not inside or bool(bad) or bool(missing))
