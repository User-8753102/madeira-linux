import sys,re
base=int(sys.argv[3],0); top=0x7ffffe000000; P=0x4000
g=[]
for l in open(sys.argv[1]):
    m=re.match(r"([0-9a-f]+)-([0-9a-f]+) (\S+)",l)
    if m: g.append((int(m[1],16)+base,int(m[2],16)+base,m[3],l.strip()))
host=[];
for l in open(sys.argv[2]):
    m=re.search(r"\b([0-9a-f]{6,})-([0-9a-f]{6,})\s+\[.*?\]\s+(\S{3})/(\S{3})",l)
    if m: host.append((int(m[1],16),int(m[2],16),m[3],l.strip()[:120]))
inwin=[h for h in host if h[1]>base and h[0]<top]
below=[h for h in host if h[1]<=base]
bad=[]
for s,e,p,l in inwin:
    if p=='---': continue
    a=s
    while a<e:
        ok=any(gs//P*P<=a<(ge+P-1)//P*P for gs,ge,_,_ in g)
        if not ok: bad.append((hex(a),l)); break
        a+=P
print("base",hex(base),"guest VMAs",len(g),"host regions",len(host),"in window",len(inwin),"below window",len(below))
print("host pages in window not covered by a guest VMA:",len(bad))
for b in bad[:20]: print(" ",b)
# guest VMAs without host backing (info only)
miss=[x[3] for x in g if not any(hs<=x[0]<he for hs,he,_,_ in inwin)]
print("guest VMAs without host region:",len(miss)); [print("  ",m) for m in miss[:10]]
print("highest host region below window:", hex(max(h[1] for h in below)) if below else None)
