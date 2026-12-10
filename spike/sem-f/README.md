# SEM-F: feasibility results

SEM-F of the [semantic search plan](https://github.com/Jason-Holt-Digital/searchlight/blob/main/docs/plans/2026-12-09-semantic-search-plan.md) asks whether multilingual-e5-small can run safely on real devices before any product code is written. Measured on 2026-12-09 with fonnx 1.4.0, the pinned int8 model (118,308,185 bytes, SHA-256 `f80102d3…c193`), and 300 real pages from the private library (every 35th non-blank page, 181 of them at the 512-token limit).

Two passes, same day:

- **First pass:** iPhone 14 Pro (Holtnet), a 2 GB Android emulator (API 33) and the M4 Mac mini. Results in `results/ios`, `results/android` (emulator) and `results/macos`. Jason then withdrew the iPhone; no iPhone runs were made after the first pass.
- **Follow-up:** a Nothing A142 phone (Android 16, 7.4 GB RAM, unrooted, over USB), the Mac mini, and Python ONNX Runtime 1.23.2 to 1.32.0. Results in `results/android-a142`, `results/macos`, `results/ort-versions.txt` and `results/tokenizer-mismatches.txt`.

## Gate: passed

| Stop condition | Result |
| --- | --- |
| fonnx cannot run off the UI isolate | Passed. Every session ran inside `Isolate.spawn` with 2 intra-op threads and only the CPU provider, on iOS, Android and macOS. The UI isolate's 16 ms timer never waited on the worker (iPhone median longest gap 18 to 21 ms across 21 runs; Nothing A142 20 to 25 ms across 6 runs). |
| Android page p50 over 400 ms | Passed on a real phone. Nothing A142: page p50 260 ms (median of 6 runs, range 221 to 261 ms), p90 320 ms (range 236 to 324 ms). |
| The 2 GB emulator is killed | Passed. No kill in 13 bench runs, 9 out-of-memory runs or the kill test. |
| A load on the 2 GB emulator kills the process before thresholds can exclude it | Passed. With ballast down to 49 MB available, the load still survived: Android's low-memory killer closed 15 background apps and swapped instead. |

## Answers

iPhone: 5 or 6 runs per setting, interleaved, on the charger at 100% battery; thermal state went from nominal to fair during the series. Emulator: 3 or 4 runs per setting, on the Mac mini's cores while the host load was 8 to 19 on 10 cores, so its timings are not a phone speed. Nothing A142: 6 bench runs at arena on / pattern off, 300 pages each, on the charger at 8% to 23% battery (it had just been switched on), thermal status none for the first run and light (1) for the other five, no battery saver. Full numbers: [`results/aggregate.txt`](results/aggregate.txt) and [`results/android-a142/aggregate.txt`](results/android-a142/aggregate.txt); every run: `results/`.

1. **Isolate, CPU provider, 2 threads.** Yes on all three platforms (see the gate table). One iPhone run paused both isolates for 8.4 s at once (a page took 9.2 s and the UI timer waited 8.4 s), which points to the whole process being suspended, not to the worker blocking the UI. On the emulator the UI timer waited up to 379 ms in some runs, while the emulator's 4 cores were shared with the 2 ORT threads on a loaded host.
2. **Peak added memory** over the baseline with a PDF open and the compact tokenizer loaded:

   | ORT arena / memory pattern | iPhone 14 Pro (`phys_footprint` peak) | 2 GB emulator (`VmHWM`) | Nothing A142 (`VmHWM`) |
   | --- | --- | --- | --- |
   | on / on (ORT default) | 304 MB [297–304] | 244 MB [241–244] | not run |
   | on / off | **294 MB [294–295]** | 242 MB [241–243] | **236 MB [231–240]**, 6 runs |
   | off / on | 335 MB [334–336] | 243 MB [242–244] | not run |
   | off / off | 323 MB [323–325] | 243 MB [242–246] | not run |

   The two platforms measure different things. `phys_footprint` counts memory the iOS compressor holds, so compressed pages still count against the app. `VmHWM` is the peak of resident pages only, so pages in swap or zram are left out and it can understate. Compare settings within a column, not iPhone against Android.

   These are lifetime peaks, so they include the reload at the end of each run. On the iPhone, a reload after release stacks on memory the release kept, which is why arena on / pattern on peaks at 304 MB while its highest sample during the 300 pages was 295 MB. On Android the peak comes from the load itself: `VmHWM` is 20 to 70 MB above the highest sample taken between pages (on the A142, highest sample +190 MB against the +236 MB peak).

   Arena on with the memory pattern off is lowest on the iPhone; on Android the settings do not differ. Page times did not differ between settings beyond run-to-run spread (iPhone p50 medians 104 to 116 ms, range 92 to 139 ms, rising with thermal state). The emulator's 243 MB sits 7 MB under the plan's 250 MB line, but that peak includes the end-of-run reload (estimated at about 10 MB from the reviewer's reading of the samples, not measured separately), and `VmHWM` leaves out swapped pages, so the 7 MB margin is not a reliable figure in either direction.

   A142 page time: p50 221 ms on the cold first run, 258 to 261 ms on the five runs at thermal status light. The run is CPU-bound on 2 ORT threads; the rise from 221 to 260 ms follows the thermal change, not a code or setting change. At 260 ms a page, the 10,619-page library would take about 46 minutes (an estimate from the p50, not run end to end).

   **After release**, sampled 0, 2, 10 and 30 s after the session is released (follow-up only; the first pass sampled 2 s):

   | Platform | Runs | Above the baseline after release | Change from 2 s to 30 s |
   | --- | --- | --- | --- |
   | Nothing A142 (`VmRSS`) | 6 bench runs | +33 to +43 MB at 0 s | none (within 1 MB) |
   | Mac mini (`phys_footprint`) | 1 | +183 MB at 0 s, +55 MB at 2 s, −56 MB at 10 s | memory returned between 2 and 10 s |
   | iPhone 14 Pro (`phys_footprint`) | 21, first pass | +159 to +210 MB at 2 s | not measured |

   On Android the memory comes back at once and stays back, so releasing the session after 2 idle minutes pays. On the Mac, memory kept falling after the 2 s sample, so a single 2 s sample cannot tell retained memory from memory that is released slowly. The iPhone figure is therefore unresolved: it may be slow release, not retention. The iPhone 10 and 30 s samples are `NOT_RUN`. Reload cost: iPhone 120 to 128 ms plus 80 ms for the first page; A142 374 ms [334–385] plus 269 ms [216–285].
3. **Tokenizer as flat typed arrays.** The compact file is 6,678,544 bytes (the JSON is 17,082,730). iPhone: loads in 1 ms and adds 6 MB, against 159 ms and 161 MB for `jsonDecode` of `tokenizer.json`. Emulator: 19 ms and 7 MB, against 1,276 ms and 77 MB. Nothing A142: 4 ms for the compact file (1 run; the JSON side was not run). The prototype Viterbi without the `Precompiled` normalizer gives Hugging Face's exact ids on 284 of 300 pages (p50 0.43 ms per page on the iPhone). On all 16 mismatching pages, the first divergence comes from the missing normalizer ([`results/tokenizer-mismatches.txt`](results/tokenizer-mismatches.txt), from `tool/tokenizer_diff.dart`, which records only the first divergence per page):
   - 15 pages contain the ellipsis character U+2026. NFKC turns it into three periods, which Hugging Face then tokenizes; the prototype emits `<unk>`.
   - 1 page has a decomposed accent (a letter followed by U+0301, the combining acute). NFKC composes it into one character (U+00ED, U+0161 in Hugging Face's tokens); the prototype tokenizes the combining mark separately.

   Whether the normalizer removes every later difference on those pages is not measured; exact parity is SEM-3's job.
4. **Universal macOS build.** Fails. fonnx's build hook stops with `Unsupported operation: No ORT input for macos-x64. Intel Apple targets are not supported.` Adding `ARCHS = arm64` to `macos/Runner/Configs/Release.xcconfig` builds and runs (`lipo -archs`: `arm64`). Tome Keeper builds universal today, so adding fonnx means an arm64-only Tome Keeper: Intel Macs lose the whole app, not only semantic search. Jason decided to drop Intel Mac support (see the plan).
5. **Cosine agreement, same token ids.** Every platform runs the same ONNX Runtime build: `GetVersionString` returns `1.31.1` and `GetBuildInfoString` returns `git-commit-id=41d4d61` on the A142 (Microsoft's `onnxruntime-android` 1.31.1 AAR) and the Mac (fonnx's `onnxruntime-osx-arm64-1.31.1`). The iPhone library is fonnx's own 1.31.1 build (`fonnx-ios-arm64-ort-1.31.1.zip`, per fonnx's pinned `native_artifacts/upstream_ort.json`); its version string was not read at runtime, because the iPhone was withdrawn.

   The gap between phones and the Mac is the CPU kernel path, not the version ([`results/ort-versions.txt`](results/ort-versions.txt), `tool/ort_versions.py` and `tool/ort_compare.py`, 50 pages):
   - A142 against the Mac's fonnx 1.31.1: minimum cosine 0.991417, mean 0.995808. The first pass measured the same 0.9914 minimum for the iPhone and the emulator, which were bit-identical to each other.
   - The Mac mini is an M4 with SME and I8MM. Python ONNX Runtime 1.31.1 on the Mac with `mlas.disable_kleidiai=1` matches the A142 to 6 decimals (minimum 1.000000 over 50 pages). Without that setting, it matches the Mac's fonnx build instead. So the phone and the Mac run the same version but different int8 kernels.
   - The emulator ran on the same M4 inside a Linux VM, which does not expose SME, and matched the iPhone. That fits the same explanation.
   - The version also moves vectors, but less: on the Mac, 1.23.2 against 1.24.1 gives minimum 0.9916 (inferred to be KleidiAI arriving for this model: 1.23.2 gives identical vectors with and without the switch; 1.24.1 with the switch off was not run), 1.26.0 against 1.27.0 gives 0.99935, and 1.27.0 through 1.32.0 are bit-identical. With KleidiAI off, 1.23.2 against 1.31.1 still gives 0.9975.
   - The first pass's "Python 1.23.2 against 1.31.1 differs by the same amount (0.9913)" was a coincidence of two different causes, not evidence that the version explains the phone gap.
6. **Out of memory and the load marker.**
   - **iPhone (first pass only).** The per-app limit is about 3.07 GB. A load with about 300 MB available survived in both sweeps, ending with 8 and 174 MB left. With 139 to 141 MB available, iOS killed the process during the load, twice. One of those runs used compressible ballast from code that was not committed; only the random-ballast run can be reproduced from this repository. These out-of-memory runs loaded with arena on and pattern on (ORT's default, not the recommended setting) and embedded 1 page, not 300. ONNX Runtime reported no error first; the process was simply gone. Levels between 140 and 300 MB, and the recommended setting, were not tried.
   - **2 GB emulator (first pass).** Never killed, down to 49 MB available, in 9 out-of-memory runs (the first version of this file said 10; 9 are committed).
   - **Nothing A142 (follow-up).** 16 runs with the committed code: random ballast in 32 MB blocks inside the app until `ActivityManager.MemoryInfo.availMem` reached the level, then a load at arena on / pattern off, 300 pages, and release samples at 2, 10 and 30 s with the ballast still held ([`results/android-a142/oom-sweep.txt`](results/android-a142/oom-sweep.txt)):

     | `availMem` at load | Runs | Survived (the rest died) |
     | --- | --- | --- |
     | 578 to 806 MB (levels 600, 700, 800) | 6 | 6 |
     | 481 to 491 MB | 2 | 1 |
     | 373 to 396 MB | 2 | 0 |
     | 280 to 305 MB | 2 | 0 |
     | 185 to 203 MB | 2 | 1 |
     | 73 to 97 MB | 2 | 0 |

     "Not survived" means the process died before writing a result and the worker logged no error. For the one death whose kernel log was captured before the log rotated (the first 300 MB run), the kernel's out-of-memory killer ended the foreground app: `Out of memory: Killed process 24979 (l.semfbenchtest) … oom_score_adj:0` ([`results/android-a142/kernel-oom.txt`](results/android-a142/kernel-oom.txt)). The cause of the other 7 deaths was not captured. The phone has 4 GB of swap (`SwapTotal: 4194300 kB`), which was full during the first 400 MB run (`SwapFree: 0 kB`, same file). Below about 500 MB the outcome is noisy, because it depends on how much of the ballast has been swapped out. `availMem` and `MemAvailable` agreed within 33 MB across 1,154 samples; `threshold` was 216 MB, and `lowMemory` was on at every sample from 136 to 212 MB and off at every sample from 223 MB up. The ballast lives in the app's own process, which makes the app the kernel's largest target. Memory pressure from other apps would instead be met by `lmkd` killing those apps first, so this sweep is a conservative case.
   - The marker written before the load survived both the iOS kill and `kill -9` during a load loop on the iPhone and the emulator, and the next launch saw it. On the A142, the next launch found the marker after all 6 deaths that happened before the 300 pages finished, and did not find it after the 2 deaths during the release samples, where the marker had already been removed as designed.

## What this changes in the plan

- `SemanticCapability`, iOS: require `os_proc_available_memory` of at least 450 MB. This is a judgement, not a measured boundary: the iPhone survived at about 300 MB (2 of 2) and was killed at about 140 MB (2 of 2), with ORT's default memory setting and 1 page. The next check is an iPhone sweep at 200, 250, 300, 350, 400 and 450 MB with the recommended setting and 300 pages, which is `NOT_RUN`.
- `SemanticCapability`, Android: require `ActivityManager.MemoryInfo.availMem` of at least 600 MB and `lowMemory` false. 600 MB is the lowest level with no death in this sweep (6 of 6 survived at 578 to 806 MB). Measured on one phone; the margin over the 236 MB peak is large because a full zram swap makes `availMem` overstate what is really free.
- Keep the 3 GB total memory minimum: no 2 or 3 GB phone has run.
- Use arena on, memory pattern off.
- Keep the 2-minute idle release on Android. On iOS, keep the session loaded for now, and measure the iPhone at 2, 10 and 30 s after release in SEM-4 before deciding.
- SEM-4's 0.999 cosine check must compare vectors from the same ONNX Runtime version and the same kernel path. A Python reference on the M4 Mac must set `mlas.disable_kleidiai=1` to match phones. `VectorSpec` records the ONNX Runtime version, so vectors are rebuilt when it changes.
- The compact tokenizer format (flat typed arrays) stands; SEM-3 adds the `Precompiled` normalizer, which causes the first divergence on every mismatching page here.
- Tome Keeper's macOS build becomes arm64-only in TK-S1, the PR that adds fonnx (Jason's decision).

## Not run

- iPhone sweep at 200 to 450 MB available, with arena on / pattern off and 300 pages: the iPhone was withdrawn after the first pass.
- iPhone memory 10 and 30 s after release, and the iPhone's runtime ORT version string.
- A142 with the other three memory settings, the JSON side of the tokenizer comparison, and the `kill -9` marker test (the phone is unrooted, so the shell cannot signal the app).
- Wacom DTHA116: `NOT_RUN`. Tried once more in the follow-up over Wi-Fi adb: no adb mDNS service and no `_adb-tls-connect` service on the LAN, and no USB device.
- macOS timing: one run per pass. Only its vectors and release samples are used.
- Emulator timing is not a phone measurement: the emulator ran on the Mac mini's cores under load.

## Rerun

These commands need the SEM-F code at commit `a1aa82c`; SEM-4 replaced the bench's prototype session and tokenizer with the package. From `example/`, with the corpus in `CORPUS` and the model in `/tmp/semf/models`:

	dart run tool/sample_pages.dart CORPUS /tmp/semf/pages.jsonl
	dart run tool/compact_tokenizer.dart /tmp/semf/models/tokenizer.json /tmp/semf/bench/tokenizer.bin
	uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with tokenizers==0.22.1 --with numpy python tool/prepare.py /tmp/semf/models /tmp/semf/pages.jsonl tool/questions.json /tmp/semf/bench
	flutter build ios --release && tool/run_ios.sh UDID /tmp/semf/ios bench 1 0
	flutter build apk --release --target-platform android-arm64 && adb -s SERIAL install build/app/outputs/flutter-apk/app-release.apk && tool/run_android.sh SERIAL push && tool/run_android.sh SERIAL /tmp/semf/phone bench 1 0
	tool/oom_sweep_android.sh SERIAL /tmp/semf/phone 800 700 600 500 400 300 200 100
	adb -s SERIAL exec-out run-as com.jasonholtdigital.semfbenchtest cat files/progress.log > /tmp/semf/progress.log && python3 tool/oom_sweep_summary.py /tmp/semf/progress.log
	uv run --no-project --python 3.12 --with numpy python tool/aggregate.py /tmp/semf/bench/reference.json RESULTS...
	for v in 1.23.2 1.31.1; do uv run --no-project --python 3.12 --with onnxruntime==$v --with numpy python tool/ort_versions.py /tmp/semf/models/model_quantized.onnx /tmp/semf/bench/tokens.json /tmp/semf/ortv; done
	uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with numpy python tool/ort_versions.py /tmp/semf/models/model_quantized.onnx /tmp/semf/bench/tokens.json /tmp/semf/ortv mlas.disable_kleidiai=1
	uv run --no-project --python 3.12 --with numpy python tool/ort_compare.py /tmp/semf/ortv phone=RESULT.json
	dart run tool/tokenizer_diff.dart /tmp/semf/models/tokenizer.json /tmp/semf/bench

Modes: `bench ARENA PATTERN`, `tok json|compact`, `oom AVAILABLE_MB`, `killtest` (use `KILL_AFTER=N`; Android needs a rooted emulator), `status`. Results from the follow-up record the ORT version and build string. The model, tokenizer, page ids and PDF are copied to the device, not bundled. The Android build is marked debuggable so `run-as` can reach its files on an unrooted phone; Dart stays AOT-compiled and ORT is native code. The test app is "SEM-F Bench Test" (`com.jasonholtdigital.semfbenchtest`); it was uninstalled from every device after these runs. Result files keep memory, timing and cosine numbers only; vectors and page text are stripped before commit.
