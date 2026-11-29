# Réécrit une archive BSD en remplaçant le membre qui définit un symbole donné par un objet fourni.
import sys, subprocess, tempfile, os
src, dst, symbol, newobj, newname = sys.argv[1:6]
data = open(src, 'rb').read()
assert data[:8] == b'!<arch>\n'
pos = 8; members = []
while pos < len(data):
    hdr = data[pos:pos+60]; name = hdr[:16].decode().strip(); size = int(hdr[48:58])
    body = data[pos+60:pos+60+size]; pos += 60 + size + (size & 1)
    if name.startswith('#1/'):
        n = int(name[3:]); real = body[:n].rstrip(b'\0').decode(); body = body[n:]
    else: real = name.rstrip('/')
    members.append((real, body))
out = []; replaced = 0
with tempfile.TemporaryDirectory() as d:
    for real, body in members:
        if real.startswith('__.SYMDEF'): continue
        p = os.path.join(d, 'm.o'); open(p, 'wb').write(body)
        syms = subprocess.run(['nm', '-gU', p], capture_output=True, text=True).stdout
        if (' ' + symbol + '\n') in syms:
            body = open(newobj, 'rb').read(); real = newname; replaced += 1
        out.append((real, body))
    files = []
    for i, (real, body) in enumerate(out):
        p = os.path.join(d, f'{i:04d}_{real}'); open(p, 'wb').write(body); files.append(p)
    if os.path.exists(dst): os.remove(dst)
    subprocess.run(['libtool', '-static', '-no_warning_for_no_symbols', '-o', dst] + files, check=True)
print('remplacés', replaced)
