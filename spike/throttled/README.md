# Throttled indexing gates

These runs replace SEM-EX's continuous-run iPhone page gate with measurements of real use: the time to index the book a reader opens, a paced run that pauses for heat, the thread and spin-waiting choice, and query latency while indexing. Measured on 2026-12-10 with fonnx 1.4.0 and ONNX Runtime 1.31.1 (`1.31.1+41d4d61f1` on the A142, `1.31.1+6af1a93` on the iPhone), using release builds of the example bench ("SEM-4 Bench Test", `com.jasonholtdigital.semfbenchtest`, modes `threads`, `openbook` and `paced`) over the private library's `PdfPageIndex.disk` (10,619 pages, 229 books). The result files hold numbers only. `summary.txt` is the output of `tool/gates.py`.

| Device | State |
| --- | --- |
| Nothing A142 (Android 16, 7.4 GB) | On the charger at 100% for every run. Battery 23.0 °C and thermal status 1 (light) at the start; 28.0 °C and status 1 at the end, with the thermal override reset. Each mode waits for status light or below before each timed run. |
| iPhone 14 Pro (Holtnet, iOS 27.2.1) | On the charger for every run, later the same day (20:35 to 22:33 UTC). Battery 85% and thermal nominal at the start; 80% and nominal at the end. Screen kept awake by the app. Each mode waits for nominal before each timed run. |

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

## Results (iPhone 14 Pro)

Same modes and gates as the A142, except that iOS pauses at `fair`, so the paced run passes if the phone never goes past fair. Every run on the charger. `summary.txt` in `results/iphone14pro` is the output of `tool/gates.py`.

| Check | Gate | Result |
| --- | --- | --- |
| Time to index one opened book: `mythic-magazine-066`, 46 pages, from starting the worker to complete vectors | 10 s or less | **4.0 s** median of 5 (range 3.8 to 4.1 s), including 88 ms to load the worker (272 ms on the first run): pass |
| Throttled run from cold, 40 min, `IndexingPacer` read every 10 s, after 20 minutes idle | Never past fair | **Pass.** Peak fair, 9 pauses for heat of 2.8 to 3.2 min (26.7 min paused). 9,157 pages, 13,734 pages per hour (41,190 per hour while running). The first pause came after 4.2 min, then the phone ran about 1 minute between 3-minute pauses |
| The same run from warm, started at nominal after 17 minutes of the runs above | Never past fair | **Pass.** Peak fair, 10 pauses of 2.8 to 3.3 min (30.8 min paused; the last one was cut off by the end of the run). 6,454 pages, 9,680 pages per hour (42,231 while running). The first pause came after 20 s |
| Pause and resume | Pauses at fair, resumes only after 2 minutes at nominal, holds within one page | **Pass.** 19 pauses and 18 resumes across the two runs (the warm run ended while paused): each resume came 120 to 130 s after the first nominal reading (2 minutes plus up to one 10 s reading interval), and at most 1 page finished after each pause call |
| Page p50 / p90 while running | — | 99.3 / 121.9 ms cold, 98.4 / 108.0 ms warm |
| Query embed plus vector scan while indexing (one every 15 s, skipped while paused) | — | p50 61.3, p90 106.4, max 112.1 ms over 52 queries (cold); 50.6, 97.6, 114.2 ms over 37 (warm) |
| Longest UI isolate gap (16 ms timer) | — | 62.7 ms cold, 56.4 ms warm |
| Added peak memory (`phys_footprint` lifetime peak over the reading when the mode started) | 323 MB | **350 MB** cold, **354 MB** warm: fails. The peak was 412 MB in both runs, from start readings of 62 and 58 MB |
| Battery cost per 1,000 pages | — | `NOT_RUN`. The phone stayed on its charger. It read 85% at the start of the session and 80% at the end while reporting charging; the drop came during the warm paced run, so the charger did not keep up with indexing, but a charging phone cannot give a cost per page |

The heat limits the iPhone, not the CPU: while running it embeds about 41,000 pages per hour, but the pacer holds it for about three quarters of the run. Running pages are as fast as SEM-4's nominal runs (p50 about 99 ms against 90.8 ms), because the pacer stops before the phone gets to serious.

## Threads and spin-waiting (iPhone 14 Pro)

Same method as the A142: 300 library pages, 5 rounds, rotating order, each run starting at nominal. Several runs ended at fair; the next run waited for nominal.

| Setting | Page p50, median (range) | CPU per page, median (range) | Idle CPU per 10 s |
| --- | --- | --- | --- |
| 2 threads, spinning on (ORT's default) | 103.7 ms (95.2 to 106.1) | 202.0 ms (175.7 to 218.6) | 146 ms (120 to 159) |
| 2 threads, spinning off | 101.7 ms (99.8 to 104.0) | 184.1 ms (182.2 to 199.1) | 133 ms (125 to 154) |
| 1 thread, spinning off | 168.1 ms (164.9 to 169.8) | 156.3 ms (155.8 to 166.9) | 126 ms (95 to 147) |

- **Spinning:** no measurable difference; page time and CPU time ranges overlap.
- **Threads:** unlike the A142, 1 thread uses less CPU time per page here: 156 against 184 ms, about 15% less, with ranges that do not overlap. It takes 1.65 times as long. CPU time per page is 1.8 times the wall time with 2 threads and 0.93 times with 1, so both threads stay busy and the second one costs some extra work per page. Energy per page could not be measured, so whether 1 thread saves battery on iPhones is open; the package keeps 2 threads.

Device state: iOS 27.2.1, on the charger, battery 85% and thermal nominal at the start (20:35 UTC); 80% and nominal at the end (22:33 UTC). Host (the Mac mini driving the phone) load 2.5 to 6.1 on 10 cores; it only copied files and launched modes.

Reproduce:

```sh
cd example
flutter build ios --release && xcrun devicectl device install app --device UDID build/ios/iphoneos/Runner.app
BENCH=/path/to/bench tool/run_ios.sh UDID push
MAX_WAIT=5400 tool/run_ios.sh UDID OUT threads 300 5
tool/run_ios.sh UDID OUT openbook mythic-magazine-066 5 2
MAX_WAIT=4200 tool/run_ios.sh UDID OUT paced 40 2 mythic-magazine-066
python3 tool/gates.py OUT
```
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
