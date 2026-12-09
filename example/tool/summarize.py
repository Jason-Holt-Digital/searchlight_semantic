"""Summarizes bench result files and checks vectors against the reference.

    uv run --no-project --python 3.12 --with numpy python tool/summarize.py \
      REFERENCE_JSON RESULT_JSON...
"""
import json, sys
import numpy as np

ref = np.array(json.load(open(sys.argv[1]))['vectors'])
for path in sys.argv[2:]:
    r = json.load(open(path))
    w = r['worker']
    head = {k: r.get(k) for k in ('platform', 'command', 'uiMaxGapMs', 'uiGapsOver50ms')}
    print(f'== {path.split("/")[-1]} {head}')
    print('   state', r.get('stateStart'), '->', r.get('stateEnd'))
    if 'error' in w:
        print('   ERROR', w['error']); continue
    if w['mode'] == 'bench':
        v = np.array(w['vectors'])
        cos = (v * ref[:len(v)]).sum(1)
        m = w['memory']
        base = m['tokenizerLoaded']['currentMb']
        print(f"   load {w['loadMs']:.0f} ms, reload {w['reloadMs']:.0f} ms (+{w['firstEmbedAfterReloadMs']:.0f} ms first embed)")
        print(f"   page ms {w['pageMs']}, tokens p50 {w['pageTokensP50']}, query ms p50 {w['queryMs']['p50']:.1f}")
        print(f"   cosine vs Python ORT over {len(cos)} pages: min {cos.min():.6f} mean {cos.mean():.6f}")
        print(f"   memory MB: app start {r['appStart']['currentMb']}, pdf {r.get('pdfOpen', {}).get('currentMb')}, "
              f"worker start {m['start']['currentMb']}, tokenizer {base}, model {m['modelLoaded']['currentMb']}, "
              f"highest during pages {m['highestCurrentDuringPagesMb']}, after pages {m['afterPages']['currentMb']}, "
              f"released {m['released']['currentMb']}, +2 s {m['released2s']['currentMb']}, reloaded {m['reloaded']['currentMb']}, "
              f"released again {m['releasedAgain']['currentMb']}")
        print(f"   peak (lifetime) {m['releasedAgain']['peakMb']} MB; added peak over tokenizer-loaded baseline "
              f"{m['releasedAgain']['peakMb'] - base} MB; available at start {m['start']['availableMb']}")
    elif w['mode'] == 'tok':
        print(f"   {w['format']}: load {w['loadMs']:.0f} ms, memory {w['before']['currentMb']} -> {w['after']['currentMb']} MB "
              f"(+{w['after']['currentMb'] - w['before']['currentMb']}), peak {w['after']['peakMb']}")
        if 'encodeMs' in w:
            print(f"   encode ms {w['encodeMs']}, exact HF matches {w['exactMatches']}/{w['texts']}")
    elif w['mode'] == 'oom':
        s = w['steps'][-1]
        print(f"   target {w['targetMb']} MB: {w['outcome']}; ballast {s['ballastMb']} MB, available at load "
              f"{s['availableMb']} MB, current {s['currentMb']} MB; end {w['end']}")
    elif w['mode'] == 'status':
        print(f"   marker present: {w['markerPresent']} ({w['marker']})")
        for line in w['progressTail'][-6:]:
            print('     ', line)
    else:
        print('  ', json.dumps(w)[:1500])
