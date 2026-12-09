"""Groups bench results by platform and ORT memory options; prints medians
and ranges across runs.

    uv run --no-project --python 3.12 --with numpy python tool/aggregate.py \
      REFERENCE_JSON RESULT_JSON...
"""
import json, sys
from collections import defaultdict
import numpy as np

ref = np.array(json.load(open(sys.argv[1]))['vectors'])
groups = defaultdict(list)
for path in sys.argv[2:]:
    r = json.load(open(path))
    w = r['worker']
    if 'error' in w:
        print('ERROR', path, w['error']); continue
    key = (r['platform'], w['mode'], w.get('format') or f"arena={int(w['arena'])} pattern={int(w['memPattern'])}") if w['mode'] in ('bench', 'tok') else None
    if key: groups[key].append(r)

def stat(xs):
    return f'{np.median(xs):.0f} [{min(xs):.0f}-{max(xs):.0f}]'

for key in sorted(groups):
    rs = groups[key]
    print(f'== {key[0]} {key[1]} {key[2]}: {len(rs)} runs')
    if key[1] == 'bench':
        ws = [r['worker'] for r in rs]
        m = [w['memory'] for w in ws]
        base = [x['tokenizerLoaded']['currentMb'] for x in m]
        peak = [x['releasedAgain']['peakMb'] for x in m]
        cos = np.concatenate([(np.array(w['vectors']) * ref[:len(w['vectors'])]).sum(1) for w in ws])
        print('   page p50 ms', stat([w['pageMs']['p50'] for w in ws]), '| p90', stat([w['pageMs']['p90'] for w in ws]),
              '| query p50', f"{np.median([w['queryMs']['p50'] for w in ws]):.1f}")
        print('   load ms', stat([w['loadMs'] for w in ws]), '| reload ms', stat([w['reloadMs'] for w in ws]),
              '| first embed after reload', stat([w['firstEmbedAfterReloadMs'] for w in ws]))
        print('   baseline (pdf+tokenizer) MB', stat(base), '| lifetime peak MB', stat(peak),
              '| added peak MB', stat([p - b for p, b in zip(peak, base)]))
        print('   model loaded +', stat([x['modelLoaded']['currentMb'] - b for x, b in zip(m, base)]),
              '| highest during pages +', stat([x['highestCurrentDuringPagesMb'] - b for x, b in zip(m, base)]),
              '| 2 s after release +', stat([x['released2s']['currentMb'] - b for x, b in zip(m, base)]),
              '| after second release +', stat([x['releasedAgain']['currentMb'] - b for x, b in zip(m, base)]))
        print(f'   cosine vs Python ORT 1.31.1: min {cos.min():.4f} mean {cos.mean():.4f} over {len(cos)} vectors')
        print('   ui max gap ms', stat([r['uiMaxGapMs'] for r in rs]), '| gaps > 50 ms', [r['uiGapsOver50ms'] for r in rs])
        print('   start', rs[0]['stateStart'], '| end of last', rs[-1]['stateEnd'])
    else:
        ws = [r['worker'] for r in rs]
        print('   load ms', stat([w['loadMs'] for w in ws]), '| memory added MB',
              stat([w['after']['currentMb'] - w['before']['currentMb'] for w in ws]))
        if 'encodeMs' in ws[0]:
            print('   encode p50 ms', [round(w['encodeMs']['p50'], 2) for w in ws], 'p99', [round(w['encodeMs']['p99'], 2) for w in ws],
                  '| exact HF matches', [f"{w['exactMatches']}/{w['texts']}" for w in ws])

# Same pages, same ids: how far apart are the platforms' vectors?
first = {}
for (platform, mode, _), rs in sorted(groups.items()):
    if mode == 'bench' and platform not in first:
        first[platform] = np.array(rs[0]['worker']['vectors'])
names = sorted(first)
for i, a in enumerate(names):
    for b in names[i + 1:]:
        c = (first[a] * first[b]).sum(1)
        print(f'cosine {a} vs {b}: min {c.min():.4f} mean {c.mean():.4f}')
