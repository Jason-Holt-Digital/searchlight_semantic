# SEM-F: feasibility results

SEM-F of the [semantic search plan](https://github.com/Jason-Holt-Digital/searchlight/blob/main/docs/plans/2026-12-09-semantic-search-plan.md) asks whether multilingual-e5-small can run safely on real devices before any product code is written. Measured on 2026-12-09 with fonnx 1.4.0 (ONNX Runtime 1.31.1), the pinned int8 model (118,308,185 bytes, SHA-256 `f80102d3…c193`), and 300 real pages from the private library (every 35th non-blank page, 181 of them at the 512-token limit).

## Gate: passed

| Stop condition | Result |
| --- | --- |
| fonnx cannot run off the UI isolate | Passed. Every session ran inside `Isolate.spawn` with 2 intra-op threads and only the CPU provider, on iOS, Android and macOS. The UI isolate's 16 ms timer never waited on the worker (iPhone median longest gap 18 to 21 ms across 21 runs). |
| Android page p50 over 400 ms | Passed on the emulator only: medians 85 to 129 ms per setting. The emulator runs on the Mac mini's cores while the host load was 8 to 19 on 10 cores, so this is not a phone speed. The Wacom tablet was unreachable, so real Android speed is `NOT_RUN`. |
| The 2 GB emulator is killed | Passed. No kill in 13 bench runs, 10 out-of-memory runs or the kill test. |
| A load on the 2 GB emulator kills the process before thresholds can exclude it | Passed. With ballast down to 49 MB available, the load still survived: Android's low-memory killer closed 15 background apps and swapped instead. |

## Answers

Medians with the range across runs. iPhone: 5 or 6 runs per setting, interleaved, on the charger at 100% battery; thermal state went from nominal to fair during the series. Emulator: 3 or 4 runs per setting. Full numbers: [`results/aggregate.txt`](results/aggregate.txt); every run: `results/`.

1. **Isolate, CPU provider, 2 threads.** Yes on all three platforms (see the gate table). One iPhone run paused both isolates for 8.4 s at once (a page took 9.2 s and the UI timer waited 8.4 s), which points to the whole process being suspended, not to the worker blocking the UI. On the emulator the UI timer waited up to 379 ms in some runs, while the emulator's 4 cores were shared with the 2 ORT threads on a loaded host.
2. **Peak added memory** over the baseline with a PDF open and the compact tokenizer loaded:

   | ORT arena / memory pattern | iPhone 14 Pro (`phys_footprint` peak) | 2 GB emulator (`VmHWM`) |
   | --- | --- | --- |
   | on / on (ORT default) | 304 MB [297–304] | 244 MB [241–244] |
   | on / off | **294 MB [294–295]** | 242 MB [241–243] |
   | off / on | 335 MB [334–336] | 243 MB [242–244] |
   | off / off | 323 MB [323–325] | 243 MB [242–246] |

   These are lifetime peaks, so they include the reload at the end of each run. On the iPhone, a reload after release stacks on memory the release kept, which is why arena on / pattern on peaks at 304 MB while its highest sample during the 300 pages was 295 MB. On Android the peak comes from the load itself: `VmHWM` is 20 to 70 MB above the highest sample taken between pages.

   Arena on with the memory pattern off is lowest on the iPhone; on Android the settings do not differ. Page times did not differ between settings beyond run-to-run spread (iPhone p50 medians 104 to 116 ms, range 92 to 139 ms, rising with thermal state). The emulator's 243 MB is under the plan's 250 MB line by 7 MB. `VmHWM` leaves out pages in swap, and the emulator swaps, so it can understate.

   **After release:** on Android, resident memory falls back to 41 to 48 MB above the baseline. On the iPhone it does not: 2 s after release, 159 to 210 MB stays above the baseline, and a reload and second release leave 243 to 303 MB. Releasing the session after 2 idle minutes would free memory on Android only. Reload cost: iPhone 120 to 128 ms plus 80 ms for the first page.
3. **Tokenizer as flat typed arrays.** The compact file is 6,678,544 bytes (the JSON is 17,082,730). iPhone: loads in 1 ms and adds 6 MB, against 159 ms and 161 MB for `jsonDecode` of `tokenizer.json`. Emulator: 19 ms and 7 MB, against 1,276 ms and 77 MB. The prototype Viterbi without the `Precompiled` normalizer already gives Hugging Face's exact ids on 284 of 300 pages (p50 0.43 ms per page on the iPhone). Exact parity is SEM-3's job.
4. **Universal macOS build.** Fails. fonnx's build hook stops with `Unsupported operation: No ORT input for macos-x64. Intel Apple targets are not supported.` Adding `ARCHS = arm64` to `macos/Runner/Configs/Release.xcconfig` builds and runs (`lipo -archs`: `arm64`). Tome Keeper builds universal today, so adding fonnx means an arm64-only Tome Keeper: Intel Macs lose the whole app, not only semantic search.
5. **Cosine agreement, same token ids.** iPhone and Android are bit-identical. Both differ from macOS: minimum cosine 0.9914, mean 0.9958 over 50 pages. macOS fonnx matches Python ONNX Runtime 1.31.1 on the Mac exactly (1.0000). Python ONNX Runtime 1.23.2 against 1.31.1 differs by the same amount (minimum 0.9913).
6. **Out of memory and the load marker.**
   - iPhone: the per-app limit is about 3.07 GB. A load with 300 MB available survived in both sweeps, ending with 8 and 174 MB left. With 139 to 141 MB available, iOS killed the process during the load (twice, once with compressible and once with random ballast). ONNX Runtime reported no error first; the process was simply gone.
   - Emulator: never killed, down to 49 MB available (see the gate table).
   - The marker written before the load survived both the iOS kill and `kill -9` during a load loop on both platforms, and the next launch saw it.

## What this changes in the plan

- `SemanticCapability`: require available memory of at least 450 MB on iOS (the measured peak of about 300 MB plus the 150 MB margin). The iPhone was killed below about 140 MB and survived at 300 MB.
- Keep the 3 GB minimum on Android until a real 2 GB phone runs: the emulator passed, but its 243 MB margin is 7 MB and `VmHWM` can understate.
- Use arena on, memory pattern off.
- Drop the 2-minute idle release on iOS; keep it on Android.
- SEM-4's 0.999 cosine check must compare against the same ONNX Runtime build on the same platform class. Desktop and mobile builds of 1.31.1 differ by 0.991. `VectorSpec` should record the ONNX Runtime version, so vectors are rebuilt when it changes.
- TK-S1: Tome Keeper's macOS build must become arm64-only, or fonnx must skip x64. "Intel Macs get text search only" is not possible with fonnx 1.4.0.

## Not run

- Wacom DTHA116: no USB adb device, no wireless-debugging service on mDNS, no LAN host with adb port 5555. Real Android speed and memory are unmeasured.
- macOS timing: one run with the host load at 7.5 to 8.7 on 10 cores. Only its vectors are used.
- Emulator timing is not a phone measurement: the emulator ran on the Mac mini's cores under load.

## Rerun

From `example/`, with the corpus in `CORPUS` and the model in `/tmp/semf/models`:

	dart run tool/sample_pages.dart CORPUS /tmp/semf/pages.jsonl
	dart run tool/compact_tokenizer.dart /tmp/semf/models/tokenizer.json /tmp/semf/bench/tokenizer.bin
	uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with tokenizers==0.22.1 --with numpy python tool/prepare.py /tmp/semf/models /tmp/semf/pages.jsonl tool/questions.json /tmp/semf/bench
	flutter build ios --release && tool/run_ios.sh UDID /tmp/semf/ios bench 1 0
	flutter build apk --release --target-platform android-arm64 && tool/run_android.sh SERIAL push && tool/run_android.sh SERIAL /tmp/semf/emu bench 1 0
	uv run --no-project --python 3.12 --with numpy python tool/aggregate.py /tmp/semf/bench/reference.json RESULTS...

Modes: `bench ARENA PATTERN`, `tok json|compact`, `oom AVAILABLE_MB`, `killtest` (use `KILL_AFTER=N`), `status`. The model, tokenizer, page ids and PDF are copied to the device, not bundled. The test app is "SEM-F Bench Test" (`com.jasonholtdigital.semfbenchtest`); it was uninstalled after these runs.
