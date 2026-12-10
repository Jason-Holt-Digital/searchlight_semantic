"""Summarizes SEM-4 bench results: medians and ranges across runs per
platform and mode, and each run's phone state.

    python3 tool/aggregate.py RESULT_JSON...
"""
import json, statistics, sys
from collections import defaultdict

groups = defaultdict(list)
for path in sys.argv[1:]:
    r = json.load(open(path))
    w = r['worker']
    if 'error' in w:
        print('ERROR', path, w['error'])
        continue
    groups[(r['platform'], w['mode'], w.get('format', ''))].append(r)


def stat(xs):
    return f'{statistics.median(xs):.1f} [{min(xs):.1f}-{max(xs):.1f}]'


def state(s):
    return {k: s.get(k) for k in ('battery', 'charging', 'thermal', 'lowPower', 'availMemMb') if k in s}


for key in sorted(groups):
    rs = groups[key]
    print(f'== {" ".join(key).strip()}: {len(rs)} runs')
    ws = [r['worker'] for r in rs]
    if key[1] == 'bench':
        m = [w['memory'] for w in ws]
        base = [x['start']['currentMb'] for x in m]
        peak = [x['releasedAgain']['peakMb'] for x in m]
        print('   runtime', sorted({w['runtime'] for w in ws}))
        print('   page p50 ms', stat([w['pageMs']['p50'] for w in ws]), '| p90', stat([w['pageMs']['p90'] for w in ws]),
              '| gaps counted', [w['pageGapsCounted'] for w in ws])
        print('   query during indexing p50 ms', stat([w['queryDuringIndexingMs']['p50'] for w in ws]),
              '| max', stat([w['queryDuringIndexingMs']['max'] for w in ws]),
              '| queries', [w['queriesDuringIndexing'] for w in ws])
        print('   query idle p50 ms', stat([w['queryIdleMs']['p50'] for w in ws]))
        print('   load ms', stat([w['loadMs'] for w in ws]), '| first embed', stat([w['firstEmbedMs'] for w in ws]),
              '| reload', stat([w['reloadMs'] for w in ws]), '| first embed after reload', stat([w['firstEmbedAfterReloadMs'] for w in ws]))
        print('   baseline MB', stat(base), '| added peak MB', stat([p - b for p, b in zip(peak, base)]),
              '| model loaded +', stat([x['modelLoaded']['currentMb'] - b for x, b in zip(m, base)]),
              '| highest during pages +', stat([x['highestCurrentDuringPagesMb'] - b for x, b in zip(m, base)]))
        for s in ('released', 'released2s', 'released10s', 'released30s'):
            print(f'   {s} +', stat([x[s]['currentMb'] - b for x, b in zip(m, base)]))
        print('   cosine vs Python (KleidiAI off): min', f"{min(w['cosine']['min'] for w in ws):.6f}",
              'mean', f"{statistics.mean(w['cosine']['mean'] for w in ws):.6f}", 'per run', [w['cosine']['count'] for w in ws])
        print('   ui max gap ms', stat([r['uiMaxGapMs'] for r in rs]), '| gaps > 50 ms', [r['uiGapsOver50ms'] for r in rs])
    elif key[1] == 'tok':
        print('   load ms', stat([w['loadMs'] for w in ws]), '| memory added MB',
              stat([w['after']['currentMb'] - w['before']['currentMb'] for w in ws]))
        if 'encodeMs' in ws[0]:
            print('   encode p50 ms', stat([w['encodeMs']['p50'] for w in ws]), '| p99', stat([w['encodeMs']['p99'] for w in ws]),
                  '| exact HF matches', [f"{w['exactMatches']}/{w['texts']}" for w in ws])
    elif key[1] == 'oom':
        for r in sorted(rs, key=lambda r: -r['worker']['targetMb']):
            w = r['worker']
            mem = w['memory']
            b = mem['beforeLoad']['currentMb']
            before = mem['beforeLoad']
            available = (before.get('activityManager') or {}).get('availMemMb', before.get('availableMb'))
            print(f"   oom {w['targetMb']}: available at load {available}, "
                  f"lowest during pages {mem['lowestAvailableDuringPagesMb']}, page p50 {w['pageMs']['p50']:.0f} ms, "
                  f"release +{mem['released']['currentMb'] - b}/+{mem['released2s']['currentMb'] - b}/"
                  f"+{mem['released10s']['currentMb'] - b}/+{mem['released30s']['currentMb'] - b} MB")
    for r in rs:
        print('   state', state(r['stateStart']), '->', state(r['stateEnd']))
