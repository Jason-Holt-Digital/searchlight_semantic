# SEM-4: device results

SEM-4 of the [semantic search plan](https://github.com/Jason-Holt-Digital/searchlight/blob/main/docs/plans/2026-12-09-semantic-search-plan.md) measures the package's `EmbedWorker`, `E5Tokenizer` and `SemanticLoadGuard` on real phones. Measured on 2026-12-10 with fonnx 1.4.0, release builds of the example bench ("SEM-4 Bench Test", `com.jasonholtdigital.semfbenchtest`), the pinned int8 model, and the same 300 private pages as SEM-F (every 35th non-blank page of the 10,619-page library, 181 at the 512-token limit). Every run in [`results/`](results); medians and ranges in [`results/aggregate.txt`](results/aggregate.txt). Result files hold numbers only, no page text.

| Phone | State during the runs |
| --- | --- |
| iPhone 14 Pro (Holtnet, iOS 27.2.1) | On the charger at 100% from start (09:04 UTC) to end (09:32 UTC). Thermal nominal for every tokenizer and bench run; the out-of-memory sweep heated it to fair, then serious (per-run state in each file). Screen kept awake by the app. |
| Nothing A142 (Android 16, 7.4 GB) | On the charger at 100% from start (09:03 UTC) to end (09:16 UTC), battery 22.0 to 27.0 °C, thermal status 1 (light) throughout. Screen kept awake by the app. |

## Results against the plan

| Check | Bar | iPhone 14 Pro | Nothing A142 |
| --- | --- | --- | --- |
| Page p50 / p90, 300 pages, 5 runs | iPhone p50 ≤ 110 ms | **90.8 / 97.0 ms** [89.9–93.6 / 95.9–100.8] | **225.5 / 241.0 ms** [223.7–226.3 / 239.3–243.0] |
| Query sent during indexing, max per run | ≤ 250 ms (iPhone) | **80 ms** median of maxima [64–88], 8 queries per run | 237 ms [208–247], 18 queries per run |
| Query on an idle worker, p50 | — | 2.5 ms | 5.2 ms |
| Added peak memory over a baseline with a PDF open | — | 311 MB [310–312] (`phys_footprint`) | 244 MB [242–245] (`VmHWM`) |
| Memory after `close()`, at 0 / 2 / 10 / 30 s | — | +183 / +183 / +44 / +29 MB; ranges [175–185] / [82–185] / [29–183] / [26–83] | +56 / +55 / +53 / +53 MB [49–61] |
| Load / first embed; reload / first embed | — | 159 / 86 ms; 158 / 81 ms | 357 / 209 ms; 373 / 215 ms |
| Cosine against Python ONNX Runtime 1.31.1 with KleidiAI off, 1,500 vectors | ≥ 0.999 | **min 1.000000** | **min 1.000000** |
| ONNX Runtime read at runtime | — | `1.31.1+6af1a93` | `1.31.1+41d4d61f1` |
| Compact tokenizer file load, 3 runs | iPhone < 100 ms and < 30 MB | **14.5 ms [13.5–22.5], +10 MB [6–10]** | 22.2 ms [22.2–22.5], +11 MB |
| `tokenizer.json` parsed instead, 3 runs | — | 170 ms, +140 MB | 505 ms, +100 MB |
| Tokenizer ids equal Hugging Face on the 300 pages | — | 300 / 300 every run | 300 / 300 every run |
| UI isolate's longest gap during a run | — | 21.6 ms [18.1–34.2], no gap over 50 ms | 26.8 ms [23.3–27.8], no gap over 50 ms |

How each number was taken:

- **Page time** is the gap between consecutive page completions with all 300 pages queued at once, which includes tokenizing in the worker and the isolate hop; gaps that also served a query are left out (292 of 299 counted on the iPhone, 282 on the A142). The limiter is the 2 ORT threads on the CPU: the worker runs one ONNX call at a time and the UI isolate never waited. The iPhone is faster than in SEM-F (104 to 116 ms there) and ran thermal nominal throughout; SEM-F's runs went to fair and serious.
- **Queries during indexing** were sent every 3 s while pages were queued. Each waited for at most the page already running, as designed. In the recorded runs the loop could send its last query just after the final page finished; that can only lower the p50, not raise the worst case, and the bench now checks again after the 3 s wait.
- **Added peak memory** is the lifetime peak at the end of the run (after the reload) minus the memory before the first load. It is higher than SEM-F's 294 MB on the iPhone because SEM-F's baseline already held the tokenizer, and the worker now loads its own copy (about 10 MB) on its isolate.
- **Release** samples are taken after `close()`, which ends the worker isolate and releases the session. On the iPhone the memory comes back between 2 and 30 s, unevenly: three of five runs were at +29 to +44 MB by 10 s; at 30 s those three held +26 to +29 MB and the other two +79 and +83 MB, down from +175 and +184 MB. The A142 returns memory at once and keeps about 53 MB, as in SEM-F.
- **Cosine**: Python runs the same int8 file with `mlas.disable_kleidiai=1`, which on the M4 Mac selects the int8 kernels phones use. Both phones matched to 6 decimals on all 300 pages in all 5 runs.
- **Tokenizer load** waits 5 s after launch before sampling. The first three runs on each phone sampled at once and measured the app's own startup instead: the iPhone's baseline moved from 18 to 85 MB across those runs and the delta read +6 to +49 MB around a 7 ms load ([`tok-unsettled/`](results/iphone/tok-unsettled)). They are kept but not used.

## iPhone out-of-memory sweep

The committed ballast code fills the app's own process with random 32 MB blocks until `os_proc_available_memory` reaches the level, then loads the worker under the load guard (arena on, memory pattern off), embeds the 300 pages, closes it, and samples memory 2, 10 and 30 s later with the ballast still held. Two passes from 450 down to 200 MB. Because ballast comes in 32 MB blocks, the memory available at load sits up to 36 MB under the level's name; the table uses the measured value. Summary: [`results/iphone/oom/oom-sweep.txt`](results/iphone/oom/oom-sweep.txt).

| Level | Available at load | Lowest during pages | Outcome | Thermal (start → end) |
| --- | --- | --- | --- | --- |
| 450 | 423, 426 MB | 250, 249 MB | survived 2 of 2 | nominal → nominal; nominal → fair |
| 400 | 393, 392 MB | 218, 219 MB | survived 2 of 2 | nominal; fair |
| 350 | 329, 328 MB | 166, 159 MB | survived 2 of 2 | nominal; fair |
| 300 | 264, 267 MB | 91, 90 MB | survived 2 of 2 | nominal; fair → serious |
| 250 | 235, 230 MB | 58, 58 MB | survived 2 of 2 | nominal → serious; serious |
| 200 | 170, 196 MB | — | **killed during the load, 2 of 2** | serious |

- iOS ended the process during the load both times, before the first page; no error came back from ONNX Runtime first. At the next launch the load guard reported `interrupted` both times, and `clear` after every survived run.
- **Threshold: 300 MB** of `os_proc_available_memory`. The boundary lies between 196 MB (killed) and 230 MB (survived); 300 MB keeps about 70 MB over the lowest survivor for a reader's PDF rendering and other app work during indexing. This replaces SEM-F's 450 MB judgement.
- Under this ballast, memory after `close()` came back within 2 s (+4 to +12 MB at 30 s), faster than on an unloaded phone, where it took 10 to 30 s.
- The sweep measures one process filling its own limit (iOS's per-app limit is about 3.07 GB on this phone), so `os_proc_available_memory` falls in step with the ballast. Other apps' memory does not count against this limit.

## Decisions

- **iOS available memory:** at least 300 MB (above).
- **iOS idle release: use it, as on Android, after 2 minutes idle.** `close()` returns most of the memory within 10 to 30 s (and within 2 s under memory pressure), and a reload costs 158 ms plus 81 ms for the first page, well inside TK-S3's 400 ms after an idle release.
- **Android gates for SEM-EX and TK-S2** (Nothing A142): page p50 at most 250 ms and p90 at most 270 ms (measured 226 and 241 ms, plus about 10%); added peak memory at most 270 MB `VmHWM` (measured 244 MB, plus 10%).

## Not run

- The 2 GB Android emulator and the Wacom DTHA116: this run was limited to the two phones above.
- A query-during-indexing bar on Android: the plan sets none; the A142 measured a 237 ms median maximum.
- Tokenizer and bench runs on battery: both phones stayed on the charger (SEM-EX runs the iPhone on battery).

## Rerun

From `example/`, with the corpus in `CORPUS` and the pinned files in `/tmp/sem4/models` (`tool/embed/fetch_model.sh` at the repository root writes them to `test/.cache/model`; add `tokenizer.json` from `test/parity/.cache`):

	dart run tool/sample_pages.dart CORPUS /tmp/sem4/pages.jsonl
	mkdir -p /tmp/sem4/bench
	uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with tokenizers==0.22.1 --with numpy python tool/prepare.py /tmp/sem4/models /tmp/sem4/pages.jsonl tool/questions.json /tmp/sem4/bench
	cp /tmp/sem4/models/model_quantized.onnx /tmp/sem4/models/tokenizer.e5tk /tmp/sem4/models/tokenizer.json /tmp/sem4/bench/
	cp SRD_PDF /tmp/sem4/bench/srd-5.1.pdf
	flutter build ios --release && xcrun devicectl device install app --device UDID build/ios/iphoneos/Runner.app && tool/run_ios.sh UDID push
	tool/run_ios.sh UDID /tmp/sem4/ios bench        # also: tok compact, tok json, oom LEVEL, status
	flutter build apk --release --target-platform android-arm64 && adb -s SERIAL install build/app/outputs/flutter-apk/app-release.apk && tool/run_android.sh SERIAL push
	tool/run_android.sh SERIAL /tmp/sem4/a142 bench
	python3 tool/aggregate.py RESULTS...
	python3 tool/oom_sweep_summary.py PROGRESS_LOG

`SRD_PDF` is the public SRD 5.1 PDF, opened before each bench run as a baseline. The test app was uninstalled from both phones after these runs.
