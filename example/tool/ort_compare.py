"""Compares Python ONNX Runtime vectors from tool/ort_versions.py with each
other and with the vectors in device bench results.

    uv run --no-project --python 3.12 --with numpy python tool/ort_compare.py \
      NPY_DIR NAME=RESULT_JSON...
"""
import glob, json, os, sys
import numpy as np

def name(path):
    return os.path.basename(path)[:-4]

def key(path):
    version, _, config = name(path).partition('+')
    return tuple(int(p) for p in version.split('.')), config

py = {name(p): np.load(p) for p in sorted(glob.glob(f'{sys.argv[1]}/*.npy'), key=key)}
dev = {}
for arg in sys.argv[2:]:
    name, path = arg.split('=', 1)
    dev[name] = np.array(json.load(open(path))['worker']['vectors'])[:50]

def cos(a, b):
    c = (a * b).sum(1)
    return f'min {c.min():.6f} mean {c.mean():.6f} identical {int((np.abs(a - b).max(1) == 0).sum())}/{len(c)}'

versions = list(py)
print('Each Python version against the previous one:')
for a, b in zip(versions, versions[1:]):
    print(f'  {a} -> {b}: {cos(py[a], py[b])}')
for name, v in dev.items():
    print(f'{name}:')
    for ver, p in py.items():
        print(f'  vs Python {ver}: {cos(v, p.astype(np.float64))}')
names = list(dev)
for i, a in enumerate(names):
    for b in names[i + 1:]:
        print(f'{a} vs {b}: {cos(dev[a], dev[b])}')
