"""Reads an Android out-of-memory sweep from the app's progress log: for
each oom run, the outcome, the phase it reached and the memory it last
logged. A run with no result and no logged error ended without the worker
returning; the log alone does not say why (check the kernel log). Pull the log with
`adb exec-out run-as com.jasonholtdigital.semfbenchtest cat files/progress.log`.

    python3 tool/oom_sweep_summary.py PROGRESS_LOG
"""
import json, re, sys

runs, run = [], None
for line in open(sys.argv[1]):
    if ' worker start ' in line:
        run = {'start': line, 'lines': []} if ' worker start oom ' in line else None
        if run: runs.append(run)
    elif run:
        run['lines'].append(line.rstrip())

for r in runs:
    level = r['start'].split('worker start oom ')[1].strip()
    lines = r['lines']
    ballast = [re.findall(r'ballast (\d+) MB available (\d+) current (\d+)', l)[0] for l in lines if ' ballast ' in l]
    load = next((l for l in lines if 'loading with' in l), None)
    loaded = next((l for l in lines if ' loaded ' in l), None)
    pages = [l for l in lines if re.search(r' page \d+ ', l)]
    survived = any('oom outcome survived' in l for l in lines)
    error = next((l for l in lines if re.match(r'\S+ error ', l)), None)
    done = any('page 300 ' in l for l in pages)
    phase = 'release samples' if done else 'pages' if loaded else 'load' if load else 'ballast'
    avail = [(lambda m: (m['activityManager'] or {}).get('availMemMb', m['availableMb']))(json.loads(l.split(' ', 3)[3])) for l in pages]
    at_load = load.split('loading with ')[1].split(' ')[0] if load else '-'
    outcome = 'survived' if survived else f'ERROR during {phase}' if error else f'no result, ended during {phase}'
    print(f"oom {level:>3}: {outcome:<36} "
          f"ballast {ballast[-1][0] if ballast else 0:>4} MB, availMem at load {at_load:>4}, "
          f"min availMem in ballast {min(int(b[1]) for b in ballast) if ballast else '-'}, "
          f"pages done {len(pages) * 50}, availMem during pages {avail} | {r['start'][:19]}")
