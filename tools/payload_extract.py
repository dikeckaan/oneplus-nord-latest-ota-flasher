"""Minimal A/B OTA payload.bin extractor (full OTAs only, no deps).
usage: python -I payload_extract.py <ota.zip|payload.bin|https://.../ota.zip> <outdir> [--list] [part ...]

With an http(s) URL only the bytes of the requested partitions are fetched
(HTTP Range requests), not the whole OTA.
"""
import sys, os, io, struct, zipfile, lzma, bz2, hashlib, time, urllib.request

class HTTPRangeFile(io.RawIOBase):
    """Seekable read-only file over HTTP Range requests."""
    def __init__(self, url):
        self.url, self.pos = url, 0
        self.size = int(self._get(0, 0)[1].split('/')[-1])
    def _get(self, start, end):
        for attempt in range(6):
            try:
                req = urllib.request.Request(self.url, headers={'Range': f'bytes={start}-{end}', 'User-Agent': 'payload_extract'})
                with urllib.request.urlopen(req, timeout=60) as r:
                    if r.status != 206: raise IOError(f'server ignored Range (HTTP {r.status})')
                    return r.read(), r.headers['Content-Range']
            except (OSError, IOError) as e:
                if attempt == 5: raise
                time.sleep(2 * (attempt + 1))
    def readable(self): return True
    def seekable(self): return True
    def tell(self): return self.pos
    def seek(self, off, whence=0):
        self.pos = off if whence == 0 else self.pos + off if whence == 1 else self.size + off
        return self.pos
    def read(self, n=-1):
        if n is None or n < 0: n = self.size - self.pos
        n = min(n, self.size - self.pos)
        if n <= 0: return b''
        out = bytearray()
        while len(out) < n:  # 32 MiB per request
            want = min(n - len(out), 32 << 20)
            data, _ = self._get(self.pos + len(out), self.pos + len(out) + want - 1)
            out += data
        self.pos += n
        return bytes(out)
    def readinto(self, b):
        d = self.read(len(b)); b[:len(d)] = d; return len(d)

def varint(b, i):
    r = s = 0
    while True:
        c = b[i]; i += 1
        r |= (c & 0x7f) << s; s += 7
        if c < 0x80: return r, i

def fields(b):
    i, out = 0, []
    while i < len(b):
        k, i = varint(b, i); f, t = k >> 3, k & 7
        if t == 0: v, i = varint(b, i)
        elif t == 2:
            n, i = varint(b, i); v = b[i:i+n]; i += n
        elif t == 1: v = b[i:i+8]; i += 8
        elif t == 5: v = b[i:i+4]; i += 4
        else: raise ValueError('wiretype %d' % t)
        out.append((f, v))
    return out

def open_payload(path):
    remote = path.lower().startswith(('http://', 'https://'))
    if remote or path.lower().endswith('.zip'):
        f = HTTPRangeFile(path) if remote else open(path, 'rb')
        z = zipfile.ZipFile(f)
        info = z.getinfo('payload.bin')
        assert info.compress_type == zipfile.ZIP_STORED, 'payload.bin compressed in zip'
        f.seek(info.header_offset)
        h = f.read(30); n, m = struct.unpack('<HH', h[26:30])
        return f, info.header_offset + 30 + n + m
    return open(path, 'rb'), 0

def main():
    src, out = sys.argv[1], sys.argv[2]
    args = sys.argv[3:]; listonly = '--list' in args
    want = [a for a in args if a != '--list']
    f, base = open_payload(src)
    f.seek(base); h = f.read(24)
    assert h[:4] == b'CrAU', 'not a payload'
    ver, msize = struct.unpack('>QQ', h[4:20]); sigsize = struct.unpack('>I', h[20:24])[0] if ver >= 2 else 0
    man = f.read(msize)
    data_off = base + 24 + msize + sigsize
    bs = 4096; parts = []
    for fn, v in fields(man):
        if fn == 3: bs = v
        if fn == 13: parts.append(v)
    os.makedirs(out, exist_ok=True)
    for p in parts:
        pf = fields(p); name = next(v for k, v in pf if k == 1).decode()
        size = sha = None
        for k, v in pf:
            if k == 7:
                for k2, v2 in fields(v):
                    if k2 == 1: size = v2
                    if k2 == 2: sha = v2.hex()
        ops = [fields(v) for k, v in pf if k == 8]
        if listonly:
            print(f'{name:24} {size}'); continue
        if want and name not in want: continue
        with open(os.path.join(out, name + '.img'), 'wb') as o:
            for op in ops:
                d = dict(); ext = []
                for k, v in op:
                    if k == 6: ext.append(dict(fields(v)))
                    else: d[k] = v
                t = d.get(1, 0); doff = d.get(2, 0); dlen = d.get(3, 0)
                f.seek(data_off + doff); blob = f.read(dlen) if dlen else b''
                if t == 0: data = blob
                elif t == 1: data = bz2.decompress(blob)
                elif t == 8: data = lzma.decompress(blob)
                elif t in (6, 7): data = None
                else: raise SystemExit(f'{name}: unsupported op type {t} (incremental OTA?)')
                pos = 0
                for e in ext:
                    sb, nb = e.get(1, 0), e.get(2, 0)
                    o.seek(sb * bs); ln = nb * bs
                    o.write(b'\0' * ln if data is None else data[pos:pos+ln]); pos += ln
            if size: o.truncate(size)
        got = hashlib.sha256(open(os.path.join(out, name + '.img'), 'rb').read()).hexdigest()
        print(f'{name:24} {size:>12} sha256 {"OK" if got == sha else "MISMATCH"}')

main()
