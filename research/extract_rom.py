import re, sys
src = open(sys.argv[1], encoding='utf-8', errors='replace').read().splitlines()
bufs = []; cur = None
for line in src:
    if re.search(r'Name \((\w+), Buffer \(0x[0-9A-F]+\)', line) and cur is None:
        cur = []; name = re.search(r'Name \((\w+)', line).group(1)
        continue
    if cur is not None:
        m = re.match(r'\s*/\* [0-9A-F]+ \*/\s+((?:0x[0-9A-F]{2},?\s*)+)', line)
        if m:
            cur += [int(x,16) for x in re.findall(r'0x([0-9A-F]{2})', m.group(1))]
        elif '})' in line:
            bufs.append((name, bytes(cur))); cur = None
for name, b in bufs:
    if b.startswith(b'<?xml'):
        print(f'===== {name} ({len(b)} bytes)'); print(b.decode('utf-8','replace'))
