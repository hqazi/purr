# frames.py DIR: dedupe consecutive identical captures, write DIR/u/NNNN.ansi and DIR/list.txt (ffmpeg concat).
import os, sys
d = sys.argv[1]; fs = sorted(f for f in os.listdir(d) if f.endswith('.ansi'))
u = os.path.join(d, 'u'); os.makedirs(u, exist_ok=True)
keep = []  # (time, text)
for f in fs:
    t = int(f[:-5]) / 1e9; txt = open(os.path.join(d, f), encoding='utf-8', errors='replace').read()
    if keep and keep[-1][1] == txt: continue
    keep.append((t, txt))
with open(os.path.join(d, 'list.txt'), 'w') as L:
    for i, (t, txt) in enumerate(keep):
        open(os.path.join(u, '%04d.ansi' % i), 'w').write(txt)
        dur = (keep[i+1][0] - t) if i + 1 < len(keep) else 3.0
        L.write("file 'u/%04d.png'\nduration %.3f\n" % (i, max(dur, 0.04)))
    L.write("file 'u/%04d.png'\n" % (len(keep) - 1))
print(len(keep))
