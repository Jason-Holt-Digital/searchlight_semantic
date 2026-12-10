# SEM-EX device runs

SEM-EX of the [semantic search plan](https://github.com/Jason-Holt-Digital/searchlight/blob/main/docs/plans/2026-12-09-semantic-search-plan.md) runs the package's `SemanticPageIndex` on phones over the private library: a `PdfPageIndex.disk` of 10,619 pages from 229 books, copied to the app's data folder, indexed into a new `VectorCollection`, then 40 questions (both English forms) embedded and scanned against the vectors, 3 rounds. Measured on 2026-12-10 with fonnx 1.4.0, ONNX Runtime 1.31.1, release builds of the example bench ("SEM-4 Bench Test", `com.jasonholtdigital.semfbenchtest`, mode `index`). Result files hold numbers only.

| Device | State |
| --- | --- |
| iPhone 14 Pro (Holtnet, iOS 27.2.1) | On the charger at 100% for both runs; it could not be unplugged from here. Run 1 started nominal (after cooling from SEM-4's serious) and reached fair after about 6 minutes and serious after about 11. Run 2 started 2 minutes after run 1 and reached serious within 300 pages. Screen kept awake by the app. |
| Nothing A142 (Android 16, 7.4 GB) | On the charger at 100%, battery 23.0 to 24.0 °C, thermal status 1 (light) at start and end. |

| Check | Gate | iPhone run 1 | iPhone run 2 | Nothing A142 (600 pages) |
| --- | --- | --- | --- | --- |
| Page p50 / p90, all pages | iPhone ≤ 110 / 130 ms; Android ≤ 250 / 270 ms | **132.2 / 145.1 ms** (fail) | **143.7 / 152.9 ms** (fail) | **236.8 / 243.3 ms** (pass) |
| Page p50 / p90 by thermal state | — | not recorded | nominal 93.8 / 97.2 (12 pages); fair 105.3 / 110.1 (287); serious 143.9 / 153.1 (10,320) | light throughout |
| Query embed plus vector scan, p50 / p90 | iPhone ≤ 15 ms at 10,619 vectors | **9.9 / 12.0 ms** (pass) | **10.9 / 13.0 ms** (pass) | 5.8 / 7.8 ms at 600 vectors |
| Added peak memory | iPhone ≤ 323 MB (SEM-F 294 + 10%); Android ≤ 270 MB `VmHWM` | **361 MB** over the reading when the mode started (fail) | **379 MB** over the opened page index (fail) | **269 MB** `VmHWM` over the reading when the mode started (pass) |
| Full library | minutes and thermal recorded | 10,619 pages in 19.3 min, nominal → serious | 10,619 pages in 20.9 min, fair → serious | 600 pages in 2.1 min |
| Longest UI isolate gap | — | 30.5 ms | 13.1 s (one stall: the slowest page took 13.5 s at the same time, so the whole process was suspended) | — |

- The thermal split assigns each book's pages to the state read when that book ends, so pages near a change can land in the next state. With that caveat, the page gate holds while the phone is nominal or fair and fails once it is serious, where 97% of run 2's pages ran. Both runs were on the charger, which the plan's on-battery condition excludes; a run on battery is `NOT_RUN`.
- Memory is measured differently from SEM-F's 294 MB, which was the model alone over a baseline with a PDF open and 300 pages. Here the peak also holds the page index being read, the batch in progress and the vectors written, and it is taken over 10,619 pages. Run 2 records the opened page index as its baseline (43 MB); its peak is 422 MB and 312 MB remain after indexing.
- Windows and Linux are `NOT_RUN`: no machine was reachable for them.

Reproduce (assets in `BENCH`: `model_quantized.onnx`, `tokenizer.e5tk`, `queries.json` and a `pages/` directory written by `tool/index_corpus.dart`):

```sh
flutter build ios --release && xcrun devicectl device install app --device UDID build/ios/iphoneos/Runner.app
BENCH=/path/to/bench tool/run_ios.sh UDID push && MAX_WAIT=3600 tool/run_ios.sh UDID OUT index
flutter build apk --release --target-platform android-arm64 && adb -s SERIAL install build/app/outputs/flutter-apk/app-release.apk
BENCH=/path/to/bench tool/run_android.sh SERIAL push && tool/run_android.sh SERIAL OUT index 600
```

The test app was uninstalled from both phones after these runs.
