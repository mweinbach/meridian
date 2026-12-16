import re,sys
for line in open(sys.argv[1]):
    if line.startswith('==='): print(line.strip()); continue
    if not line.startswith('t'): continue
    t=line.split(':')[0]
    items=re.findall(r'\[(\S+) n(\d+) v([\d.]+) r([\d.]+) dv([\d.]+) dw([\d.]+) d(-?[\d.]+)',line)
    print(t, len(items), ' '.join(f"{i[0]}:n{i[1]},v{i[2]},r{i[3]},dv{i[4]},dw{i[5]},d{i[6]}" for i in items[:6]))
