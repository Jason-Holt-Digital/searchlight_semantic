"""Summarizes threads, openbook and paced results from the device bench.

    python3 tool/gates.py RESULTS_DIR...

Prints one block per result file: median and range per thread setting,
open-book times, and the throttled run's pages per hour, pauses and heat.
"""

import json
import statistics
import sys
from pathlib import Path


def spread(xs):
    return f"{statistics.median(xs):.1f} (range {min(xs):.1f} to {max(xs):.1f}, n={len(xs)})"


def threads(w):
    rows = {}
    for r in w["runs"]:
        rows.setdefault((r["threads"], r["spinning"]), []).append(r)
    for (t, s), runs in sorted(rows.items()):
        print(
            f"  {t} threads, spin {'on ' if s else 'off'}: "
            f"page p50 {spread([r['pageMs']['p50'] for r in runs])} ms; "
            f"CPU {spread([r['cpuMsPerPage'] for r in runs])} ms/page; "
            f"idle CPU {spread([r['idleCpuMsPer10s'] for r in runs])} ms/10 s; "
            f"end thermal {sorted({str(r['end']['thermal']) for r in runs})}"
        )


def openbook(w):
    runs = w["runs"]
    print(
        f"  {w['pages']} pages, {w['threads']} threads: "
        f"total {spread([r['totalMs'] / 1000 for r in runs])} s, "
        f"load {spread([r['loadMs'] for r in runs])} ms, "
        f"all complete {all(r['complete'] and r['vectors'] == r['pages'] for r in runs)}"
    )


def paced(w):
    pauses = w["pauses"]
    lengths = [(p["endS"] - p["startS"]) / 60 for p in pauses]
    minutes = {}
    samples = w["samples"]
    for a, b in zip(samples, samples[1:]):
        key = str(a["thermal"])
        minutes[key] = minutes.get(key, 0) + (b["atS"] - a["atS"]) / 60
    print(
        f"  {w['minutes']:.1f} min, {w['pages']} pages, "
        f"{w['pagesPerHour']:.0f} pages/h ({w['pagesPerRunningHour']:.0f} while running), "
        f"finished library {w['finishedLibrary']}"
    )
    print(
        f"  pauses {len(pauses)}, paused {w['pausedMinutes']:.1f} min"
        + (f", each {min(lengths):.1f} to {max(lengths):.1f} min" if lengths else "")
        + f", reasons {sorted({p['reason'] for p in pauses})}, "
        f"most pages after a pause {w['mostPagesAfterPause']}"
    )
    print(
        f"  peak thermal {w['peakThermal']}, minutes by thermal "
        + ", ".join(f"{k} {v:.1f}" for k, v in sorted(minutes.items()))
    )
    print(
        f"  page p50/p90 {w['pageMs']['p50']:.1f}/{w['pageMs']['p90']:.1f} ms, "
        f"query+scan p50/p90/max {w['queryAndScanMs']['p50']:.1f}/"
        f"{w['queryAndScanMs']['p90']:.1f}/{w['queryAndScanMs']['max']:.1f} ms "
        f"({w['queriesTimed']}), CPU {w['cpuMsPerPage']:.0f} ms/page"
    )
    m = w["memory"]
    print(
        f"  memory start {m['start']['currentMb']} MB, highest peak "
        f"{m['highestPeak']['peakMb']} MB, added {m['highestPeak']['peakMb'] - m['start']['currentMb']} MB"
    )


for root in sys.argv[1:]:
    for path in sorted(Path(root).rglob("*.json")):
        d = json.loads(path.read_text())
        w = d["worker"]
        if "error" in w:
            print(f"{path.name}: error {w['error']}")
            continue
        mode = {"threads": threads, "openbook": openbook, "paced": paced}.get(w.get("mode"))
        if mode is None:
            continue
        print(f"{path.name} ({d['stateStart'].get('thermal')} -> {d['stateEnd'].get('thermal')}, "
              f"UI max gap {d['uiMaxGapMs']:.1f} ms)")
        mode(w)
