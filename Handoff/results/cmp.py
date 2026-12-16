import sys, statistics as st, re, random
def load(f): return [int(x) for x in open(f).read().split('ticks: ')[1].split()]
base = load(sys.argv[1])
br = {}
for line in open(sys.argv[2]):
    m = re.match(r'k=(\d+) .*rest=(\d+)', line)
    if m: br[int(m.group(1))] = int(m.group(2))
ks = sorted(br)
a = [br[k] for k in ks]; b = [base[k] for k in ks]
d = [x - y for x, y in zip(a, b)]
print('branch median', st.median(a), 'mean', round(sum(a)/len(a),1), 'never', sum(1 for x in a if x>=3000))
print('base   median', st.median(b), 'mean', round(sum(b)/len(b),1))
print('later', sum(1 for x in d if x > 0), 'earlier', sum(1 for x in d if x < 0), 'same', sum(1 for x in d if x == 0), 'mean diff', round(sum(d)/len(d),1))
random.seed(1); bs=[]
for _ in range(2000):
    idx=[random.randrange(len(ks)) for _ in ks]
    bs.append(st.median([a[i] for i in idx])-st.median([b[i] for i in idx]))
bs.sort(); print('median diff 95%', bs[50], bs[1950])
