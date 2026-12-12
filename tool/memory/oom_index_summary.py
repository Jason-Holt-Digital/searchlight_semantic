"""Summarises bench oomindex runs from progress.log, one line per run.

python3 tool/memory/oom_index_summary.py progress.log
"""

import json
import re
import sys
from pathlib import Path

runs = []
cur = None
for line in Path(sys.argv[1]).read_text().splitlines():
    m = re.search(r"worker start (\S+) (.*)", line)
    if m:
        cur = None
        if m[1] == "oomindex":
            p = m[2].split()
            cur = {
                "target": int(p[0]),
                "pauseMb": int(p[2]) if len(p) > 2 else None,
                "outcome": "killed",
                "readings": [],
                "pauses": 0,
                "ts": line[:19],
            }
            runs.append(cur)
        continue
    if cur is None:
        continue
    j = re.search(r"(\{.*\})", line)
    if j and any(k in line for k in ("loaded ", " page ", "pause", "resume")):
        d = json.loads(j[1])
        am = d.get("activityManager") or {}
        kind = (
            "load"
            if "loaded " in line
            else "pause"
            if "pause at" in line
            else "resume"
            if "resume" in line
            else "page"
        )
        cur["readings"].append(
            (kind, am.get("availMemMb", d.get("availableMb")), am.get("lowMemory"))
        )
        if kind == "pause":
            cur["pauses"] += 1
    if "outcome" in line:
        cur["outcome"] = line.split("outcome ", 1)[1].strip()

for r in runs:
    rd = r["readings"]
    load = next((a for k, a, _ in rd if k == "load"), None)
    pages = [a for k, a, _ in rd if k == "page"]
    low = any(flag for _, _, flag in rd)
    print(
        f"{r['ts']} target {r['target']:4} pause {r['pauseMb']!s:4} {r['outcome']:14} "
        f"load {load} pages {len(pages) * 50:4} lowest {min(pages) if pages else None} "
        f"last {rd[-1][1] if rd else None} pauses {r['pauses']} lowMemory {low}"
    )
