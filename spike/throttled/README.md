# Throttled indexing gates

These runs replace SEM-EX's continuous-run iPhone page gate with measurements of real use: the time to index the book a reader opens, a paced run that pauses for heat, the thread and spin-waiting choice, and query latency while indexing. Measured on 2026-12-10 with fonnx 1.4.0 and ONNX Runtime 1.31.1 (`1.31.1+41d4d61f1`), using release builds of the example bench ("SEM-4 Bench Test", `com.jasonholtdigital.semfbenchtest`, modes `threads`, `openbook` and `paced`) over the private library's `PdfPageIndex.disk` (10,619 pages, 229 books). The result files hold numbers only. `summary.txt` is the output of `tool/gates.py`.

| Device | State |
| --- | --- |
| Nothing A142 (Android 16, 7.4 GB) | On the charger at 100% for every run. Battery 23.0 °C and thermal status 1 (light) at the start; 28.0 °C and status 1 at the end, with the thermal override reset. Each mode waits for status light or below before each timed run. |
| iPhone 14 Pro (Holtnet) | `NOT_RUN`. The phone was locked and was then withdrawn until later; the test app was installed, never ran a mode, and was uninstalled. |

## Results (Nothing A142)

| Check | Gate | Result |
| --- | --- | --- |
| Time to index one opened book: `mythic-magazine-066`, 46 pages (the library's mean is 46.4), from starting the worker to complete vectors, starting cool | 20 s or less | **9.3 s** median of 5 (range 8.9 to 9.6 s), including 0.33 s to load the worker: pass |
| Throttled run from cool, 40 min, `IndexingPacer` read every 10 s | Never past moderate (status 2) | **Pass.** Peak status 1 (light) on its own. 9,159 pages, 13,734 pages per hour (14,780 per hour while running) |
| Pause and resume | Pauses at moderate, resumes only after 2 minutes at light or below, holds within one page | **Pass** in a separate 6-minute run with the corrected pacer (`paced-6-…json`): moderate injected by `cmd thermalservice override-status 2` from 14:02:56 to 14:03:56 UTC; paused at the first moderate reading, first light reading 140.7 s, resumed at 270.7 s (130 s later, the 2 minutes plus one 10 s reading interval); 1 page finished after the pause call. The 40-minute run used the first version of the pacer, which counted the 2 minutes from the last warm reading: it paused once for 2.8 minutes and resumed 110 s after the first light reading, which fails this gate and led to the fix |
| Pages per running minute over the run | — | 229 to 255 per 5-minute window, with no downward trend, so heat did not slow the CPU |
| Query embed plus vector scan while indexing (one every 15 s) | — | p50 150.6, p90 263.6, max 314.6 ms over 148 queries; a query waits for the page being embedded (about 250 ms here) |
| Longest UI isolate gap (16 ms timer) | — | 52.1 ms over the 40 min |
| Added peak memory (`VmHWM` over the reading when the mode started) | 270 MB | **257 MB** in the 40-minute run, **275 MB** in the 6-minute run: fails in one of two. The peak itself was 475 and 477 MB; the start readings differed (218 and 202 MB) |
| Battery cost per 1,000 pages (`BATTERY_PROPERTY_CHARGE_COUNTER`) | — | `NOT_RUN`. The phone could not be unplugged from here; on the charger at 100% the counter read 4,998,000 µAh before and after. `ENERGY_COUNTER` is not supported on this phone |

Pages are pages embedded. When the deadline stops a run, the batch in progress (at most 31 pages) is not committed, so at most that many fewer pages are kept in the index.

The whole-library page p50 (294.3 ms) is higher than the 300-page runs below (244 ms) because the library mixes short and full pages: the mean wall time per page over the run is 244 ms (about 246 pages per running minute), while the median page is a full 512-token page.

## Threads and spin-waiting (Nothing A142)

300 library pages per run, 5 rounds, the three settings in an order that rotates each round, each run starting at status light or below. CPU time is the whole process's `getrusage` user plus system time, which includes the Flutter UI's 16 ms timer; idle CPU is the 10 s after the pages with the worker still open.

| Setting | Page p50, median (range) | CPU per page, median (range) | Idle CPU per 10 s |
| --- | --- | --- | --- |
| 2 threads, spinning on (ORT's default) | 240.4 ms (228.7 to 243.3) | 452.5 ms (438.9 to 492.2) | 501 ms (500 to 569) |
| 2 threads, spinning off | 244.1 ms (242.6 to 308.6) | 445.4 ms (444.6 to 565.9) | 501 ms (487 to 561) |
| 1 thread, spinning off | 458.9 ms (456.4 to 465.2) | 446.2 ms (444.6 to 487.8) | 487 ms (476 to 571) |

- **Spinning:** no measurable difference in page time or CPU time; the ranges overlap. The package turns it off anyway, as ONNX Runtime documents that spinning costs CPU and power while threads wait, and here it bought no speed.
- **Threads:** 1 thread uses the same CPU time per page but takes 1.9 times as long, so it saves no measured work and finishes later. Energy per page could not be measured (see battery above), so the choice is by time per page at the same heat: **2 threads, spinning off** (the `EmbedWorker.start` defaults).
- The limiter is the int8 matrix work on the CPU: CPU time per page is about 1.8 times the wall time with 2 threads, so both threads stay busy.

## iPhone checks for later

Run in one session on Holtnet, from cold, with the same modes: `threads 300 5`, `openbook mythic-magazine-066 5 2`, `paced 40 2 mythic-magazine-066` (iOS pauses at `fair`; pass if it never passes fair), and battery cost per 1,000 pages unplugged (`UIDevice.batteryLevel` across 2,000 or more pages against an idle baseline).

Reproduce from `example/` on Android 10 (API 29) or later, which reports thermal status (assets in `BENCH`: `model_quantized.onnx`, `tokenizer.e5tk`, `queries.json` and a `pages/` directory written by the repository's `tool/index_corpus.dart`):

```sh
cd example
flutter build apk --release --target-platform android-arm64 && adb -s SERIAL install build/app/outputs/flutter-apk/app-release.apk
BENCH=/path/to/bench tool/run_android.sh SERIAL push
MAX_WAIT=5400 tool/run_android.sh SERIAL OUT threads 300 5
tool/run_android.sh SERIAL OUT openbook mythic-magazine-066 5 2
MAX_WAIT=3600 tool/run_android.sh SERIAL OUT paced 40 2 mythic-magazine-066
python3 tool/gates.py OUT
```

The test app was uninstalled from both phones after these runs.
