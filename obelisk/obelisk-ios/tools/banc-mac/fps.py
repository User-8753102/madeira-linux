import re, sys, statistics
for d in sys.argv[1:]:
    rows=[]
    for l in open(d+"/host.log",errors="replace"):
        m=re.search(r"relevé t=([0-9.]+) s.*?arène=([0-9.]+).*?images/s=([0-9]+) image_max=([0-9]+)",l)
        if m: rows.append((float(m[1]),float(m[2]),int(m[3]),int(m[4])))
    first=next((t for t,a,i,mx in rows if i>20),None)
    print(d, "premières images>20 à", first)
    for lo in range(0,int(rows[-1][0])+1,30):
        w=[r for r in rows if lo<=r[0]<lo+30]
        if w: print(f"  {lo:4d}-{lo+30:4d}s  i/s méd={statistics.median(r[2] for r in w):5.0f} max_img={max(r[3] for r in w):5d}ms arène={w[-1][1]:.0f}")
