#!/usr/bin/env python3
# reorder.py PCAP: how far behind the newest record each incoming DTLS application record arrived. Prints counts only.
import struct, sys, collections
d = open(sys.argv[1], 'rb').read()
if len(d) < 24: print('no capture'); sys.exit(0)
e = '<' if d[:4] in (b'\xd4\xc3\xb2\xa1', b'\x4d\x3c\xb2\xa1') else '>'
link = struct.unpack(e + 'I', d[20:24])[0]
skip = {1: 14, 113: 16, 276: 20, 101: 0}[link]
flows = {}; pos = 24
while pos + 16 <= len(d):
    n = struct.unpack(e + 'I', d[pos + 8:pos + 12])[0]; p = d[pos + 16:pos + 16 + n]; pos += 16 + n
    ip = p[skip:]
    if len(ip) < 28 or ip[0] >> 4 != 4 or ip[9] != 17: continue
    h = (ip[0] & 15) * 4; u = ip[h + 8:]
    if len(u) < 13 or u[0] != 23 or u[1] != 0xfe or u[3:5] != b'\x00\x01': continue
    k = ip[h:h + 4]; seq = int.from_bytes(u[5:11], 'big')
    f = flows.setdefault(k, dict(n=0, top=-1, late=0, late64=0, late1024=0, far=0, seen=set()))
    f['n'] += 1; f['seen'].add(seq)
    if seq > f['top']: f['top'] = seq
    else:
        b = f['top'] - seq; f['late'] += 1; f['late64'] += b >= 64; f['late1024'] += b >= 1024; f['far'] = max(f['far'], b)
for f in sorted(flows.values(), key=lambda f: -f['n'])[:1]:
    print('records=%d lost_on_path=%d late=%d late_64_or_more=%d late_1024_or_more=%d farthest=%d' % (f['n'], f['top'] + 1 - len(f['seen']), f['late'], f['late64'], f['late1024'], f['far']))
if not flows: print('no records')
