# searchlight_semantic

[![Pub Version](https://img.shields.io/pub/v/searchlight_semantic)](https://pub.dev/packages/searchlight_semantic)
[![License: Apache 2.0](https://img.shields.io/badge/License-Apache%202.0-blue.svg)](LICENSE)
[![Repository](https://img.shields.io/badge/repository-Jason--Holt--Digital%2Fsearchlight__semantic-24292f)](https://github.com/Jason-Holt-Digital/searchlight_semantic)

`searchlight_semantic` adds local meaning-based search to [Searchlight](https://pub.dev/packages/searchlight) using the int8 ONNX export of `multilingual-e5-small` (384-dimensional vectors, 512-token input window) through [`fonnx`](https://pub.dev/packages/fonnx) and ONNX Runtime over Dart FFI.

Key constraints before you adopt this package:

- **Semantic search is opt-in.** Searchlight's full-text search works without this package. When you add `searchlight_semantic`, nothing downloads or loads until your app starts it explicitly (for example, when a user turns semantic search on). Text search keeps working while pages are embedded and whenever semantic search is unsupported or fails.
- **The model is not bundled.** The package contains Dart code and depends on `fonnx` for native ONNX Runtime binaries. Your app downloads the two pinned files (126,224,280 bytes uncompressed: the 118 MB ONNX model and the 7.9 MB compact tokenizer) on demand and verifies their SHA-256 hashes once.
- **Native platforms only.** Importing `package:searchlight_semantic/searchlight_semantic.dart` pulls in `dart:io`, `dart:ffi`, `dart:isolate`, and `fonnx`'s FFI bindings. It does not compile for the web. On macOS, `fonnx` 1.4.0 supports Apple silicon (`arm64`) only and fails universal macOS builds.

## Overview

Import the single public library `package:searchlight_semantic/searchlight_semantic.dart`.

| Task | API | Role |
| --- | --- | --- |
| Pin and check model files | `E5Model` | File names, exact byte sizes, SHA-256 hashes, `checkSizes()`, and `verifyHashes()` |
| Gate download and load on device specs | `SemanticCapability`, `DeviceFacts`, `Capability`, `CapabilityProblem` | Pure-Dart check of platform, CPU architecture, OS version, total memory, low-memory flag, and available memory |
| Detect OS kills during load | `SemanticLoadGuard`, `LoadGuardState` | Marker file written before load and cleared after the first successful embed; blocks after two consecutive unfinished loads |
| Embed queries and pages off the UI isolate | `EmbedWorker`, `EmbedException`, `EmbedFailure` | One CPU ONNX Runtime session on a worker isolate; serves queries ahead of queued passages |
| Pace indexing and order the books | `IndexingPacer`, `DeviceConditions`, `ThermalState`, `PauseReason`, `IndexingQueue` | Pauses for heat, power saving and low battery with a 2-minute cool-down; indexes the open book, its Set and recent books first |
| Build and resume per-page vectors | `SemanticPageIndex`, `SemanticProgress`, `PageBatchReader` | Embeds pages into Searchlight's `VectorCollection` in resumable 32-page batches with `pause()`, `resume()`, cancellation, and `SemanticPageIndex.spec()` |
| Tokenize text directly | `E5Tokenizer` | Zero-parse Dart port of `multilingual-e5-small`'s XLM-RoBERTa SentencePiece unigram tokenizer reading `tokenizer.e5tk` |

## Platform and architecture support

`SemanticCapability.architectures` and `SemanticCapability.minOsVersion` enforce the platform matrix below.

| Platform | Supported architectures | Unsupported architectures | Minimum OS | Verification status |
| --- | --- | --- | --- | --- |
| iOS (`DevicePlatform.iOS`) | `arm64` (device and simulator) | `x64` (Intel simulator), `armv7`, `x86` | iOS 17 (`osVersion >= 17`) | Measured on iPhone 14 Pro |
| Android (`DevicePlatform.android`) | `arm64`, `x64` | `armv7`, `x86` | Android 8 / API 26 (`osVersion >= 26`) | Measured on Nothing A142 and a 2 GB API 33 emulator |
| macOS (`DevicePlatform.macOS`) | `arm64` (Apple silicon) | `x64` (Intel) | macOS 14 (`osVersion >= 14`) | Tested on M4 Mac mini (memory threshold unmeasured) |
| Windows (`DevicePlatform.windows`) | `x64`, `arm64` | `armv7`, `x86` | Windows 10 (`osVersion >= 10`) | Not run on any Windows machine |
| Linux (`DevicePlatform.linux`) | `x64`, `arm64` (`aarch64`) | `armv7`, `x86` | None enforced | Package tests run on Linux `x64` in CI; memory thresholds unmeasured on device |
| Web (`dart2js` / `dart2wasm`) | None | All | Not supported | Does not compile |

`CpuArchitecture.other` is rejected on every platform. On Android, `fonnx` 1.4.0 ships an `armeabi-v7a` binary, but `SemanticCapability` excludes `armv7` (and `x86`).

### macOS builds must be `arm64` only

`fonnx` 1.4.0 ships no `macos-x64` ONNX Runtime library. Its native-assets build hook fails a universal macOS build with:

```text
Unsupported operation: No ORT input for macos-x64. Intel Apple targets are not supported.
```

In a Flutter app targeting macOS, set `ARCHS = arm64` in `macos/Runner/Configs/Release.xcconfig`. Adding `searchlight_semantic` drops Intel Mac support for the entire macOS app, not only semantic search.

### Apps that also build for the web

Because `package:searchlight_semantic/searchlight_semantic.dart` unconditionally imports `dart:io`, `dart:ffi`, and `dart:isolate`, keep it behind a conditional import in Flutter apps that also target the web:

```dart
export 'meaning_io.dart' if (dart.library.js_interop) 'meaning_web.dart';
```

On the web, `meaning_web.dart` omits `searchlight_semantic` and leaves Searchlight running text search only. Searchlight's [example app](https://github.com/Jason-Holt-Digital/searchlight/tree/main/example) uses this layout (`lib/src/meaning.dart`, `lib/src/meaning_io.dart`, `lib/src/meaning_web.dart`).

## Installation

Requires Dart `^3.14.0` and `searchlight` `^0.4.2`. Add both packages to `pubspec.yaml`:

```yaml
dependencies:
  searchlight: ^0.4.2
  searchlight_semantic: ^0.1.0
```

Or add them from the command line:

```bash
dart pub add searchlight searchlight_semantic

# or in a Flutter project
flutter pub add searchlight searchlight_semantic
```

If you index PDF pages, also add [`searchlight_pdf`](https://pub.dev/packages/searchlight_pdf) for `PdfPageIndex`. `SemanticPageIndex` does not depend on `searchlight_pdf` and accepts any `PageBatchReader` callback.

## Model files (not bundled)

`E5Model` expects two pinned files in one directory (126,224,280 bytes total, about 126 MB):

| Constant | File name | Exact bytes (`*Bytes`) | SHA-256 (`*Sha256`) |
| --- | --- | --- | --- |
| `E5Model.modelFile` | `model_quantized.onnx` | `118308185` | `f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193` |
| `E5Model.tokenizerFile` | `tokenizer.e5tk` | `7916095` | `f506f58211e106df29344ebb12ac760c962e03cacb60bd8a44d51b90b3952600` |

Provenance of the pinned files:

- **`model_quantized.onnx`**: `Xenova/multilingual-e5-small` `onnx/model_quantized.onnx` at revision `761b726dd34fb83930e26aab4e9ac3899aa1fa78`.
- **`tokenizer.e5tk`**: Published on GitHub Releases at [`tokenizer-e5-small-v1`](https://github.com/Jason-Holt-Digital/searchlight_semantic/releases/tag/tokenizer-e5-small-v1). You can also build it reproducibly from `intfloat/multilingual-e5-small` `tokenizer.json` at revision `614241f622f53c4eeff9890bdc4f31cfecc418b3` (SHA-256 `0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39`) using `tool/tokenizer/compact.dart`.

Your app chooses where to host and how to download these files (your own CDN or object store, or the pinned upstream URLs below as used in Searchlight's example app):

```dart
import 'package:searchlight_semantic/searchlight_semantic.dart';

const modelUrls = {
  E5Model.modelFile:
      'https://huggingface.co/Xenova/multilingual-e5-small/resolve/'
      '761b726dd34fb83930e26aab4e9ac3899aa1fa78/onnx/model_quantized.onnx',
  E5Model.tokenizerFile:
      'https://github.com/Jason-Holt-Digital/searchlight_semantic/releases/'
      'download/tokenizer-e5-small-v1/tokenizer.e5tk',
};
```

Verification rules:

- Write each download to a temporary file (for example `*.part`), check it against `E5Model.modelSha256` or `E5Model.tokenizerSha256`, and only then rename it into place, so a file with its final name has always passed the check. Searchlight's example app does this.
- Alternatively, call `await model.verifyHashes()` once after both files are in place. It streams both files (126 MB) and compares their SHA-256 digests with the pinned values. Delete the files and retry if it returns `false`.
- Do not call `verifyHashes()` on every launch. `EmbedWorker.start(model)` calls `model.checkSizes()` automatically, checking existence and exact byte sizes and failing with `EmbedFailure.missingFile` or `EmbedFailure.wrongSize` if either file is missing or truncated.

## Capability checks and memory thresholds

`SemanticCapability.check(DeviceFacts)` is a pure function. It does not call platform APIs itself; your app reads device facts natively and passes them in. Call it **before downloading** the model and again **before every load**, because available memory changes over time.

Checks run in fixed order, stopping at the first failure:

1. `CapabilityProblem.architecture` — `facts.architecture` is not in `SemanticCapability.architectures[facts.platform]`.
2. `CapabilityProblem.osVersion` — `facts.osVersion` is below `SemanticCapability.minOsVersion[facts.platform]` (when the platform defines one).
3. `CapabilityProblem.totalMemory` — `facts.totalMemoryMb < 2560`.
4. `CapabilityProblem.lowMemory` — `facts.lowMemory` is `true`.
5. `CapabilityProblem.availableMemory` — `facts.availableMemoryMb < SemanticCapability.minAvailableMemoryMb[facts.platform]`.

When a check fails, `Capability.isSupported` is `false`, `Capability.problem` names the check that failed, and `Capability.reason` holds a plain user-facing sentence explaining why.

### Memory thresholds by platform

Pass `totalMemoryMb` and `availableMemoryMb` in **MiB** (`bytes >> 20`).

| Check | Threshold | What the app reads | What the threshold means |
| --- | --- | --- | --- |
| Total physical memory (all platforms) | `>= 2560` MiB (`minTotalMemoryMb`) | OS-reported physical RAM (`ProcessInfo.physicalMemory` on iOS, `ActivityManager.MemoryInfo.totalMem` on Android, `hw.memsize` via `sysctlbyname` on macOS, and OS equivalents on Windows and Linux) | Excludes nominal 2 GB devices (which report below 2,560 MiB) while allowing nominal 3 GB devices (which report about 2.7 to 2.9 GiB after kernel reservation). No 2 GB or 3 GB physical device has been measured. |
| Low-memory flag (Android) | `lowMemory == false` | `ActivityManager.MemoryInfo.lowMemory` on Android; `false` elsewhere | Blocks loads when Android reports active system memory pressure. |
| Available memory — iOS | `>= 300` MiB | `os_proc_available_memory() >> 20` | Remaining headroom under iOS's per-app memory limit (about 3.07 GB on the tested iPhone 14 Pro; other apps' memory does not count against this limit). On the iPhone 14 Pro, model load plus 300 pages survived 10 of 10 runs at 230 to 426 MiB available and was killed by iOS during load 2 of 2 times at 170 and 196 MiB. The 300 MiB floor leaves about 70 MiB of margin above the lowest survivor. |
| Available memory — Android | `>= 600` MiB (plus `lowMemory == false`) | `ActivityManager.MemoryInfo.availMem >> 20` | System-wide available memory. On the Nothing A142 (7.4 GB RAM, 4 GB zram swap), 600 MiB was the lowest tested level with zero kills (6 of 6 survived at 578 to 806 MiB; 8 of 10 died between 73 and 491 MiB). The floor sits well above the ~244 MiB resident peak (`VmHWM`) because full zram swap causes `availMem` to overstate free memory. |
| Available memory — macOS, Windows, Linux | `>= 450` MiB | System available memory (for example, `total * kern.memorystatus_level ~/ 100` via `sysctlbyname` on macOS) | Set to the iPhone peak (~300 MB) plus a 150 MB margin; not measured via an out-of-memory sweep on desktop. |

```dart
import 'package:searchlight_semantic/searchlight_semantic.dart';

Capability checkAndroidDevice({
  required CpuArchitecture architecture,
  required int apiLevel,
  required int totalMemBytes,
  required int availMemBytes,
  required bool lowMemory,
}) {
  return SemanticCapability.check(
    DeviceFacts(
      platform: DevicePlatform.android,
      architecture: architecture,
      osVersion: apiLevel,
      totalMemoryMb: totalMemBytes >> 20,
      availableMemoryMb: availMemBytes >> 20,
      lowMemory: lowMemory,
    ),
  );
}
```

## Crash protection (`SemanticLoadGuard`)

`EmbedWorker` catches missing files, wrong sizes, ONNX Runtime errors, and worker isolate crashes and reports them as `EmbedException`. It cannot catch the OS terminating the entire process (iOS Jetsam or Android's out-of-memory killer). `SemanticLoadGuard` persists a marker file (`semantic_load.marker`) across process death so an app does not crash in a loop on launch.

- Create `SemanticLoadGuard(directory)` on an existing support directory.
- Inspect `guard.state` before starting `EmbedWorker`:
  - `LoadGuardState.clear` (`unfinishedLoads == 0`): no unfinished load; safe to start.
  - `LoadGuardState.interrupted` (`unfinishedLoads == 1`): the previous load never reached `succeeded()`. Keep semantic search off on startup and ask the user before retrying.
  - `LoadGuardState.blocked` (`unfinishedLoads >= 2`): two loads in a row never reached `succeeded()`. Treat the device as unsupported; calling `begin()` throws `StateError`.
- Call `guard.begin()` right before `EmbedWorker.start(model)` (writes atomically via `semantic_load.marker.tmp` with `flush: true` and rename).
- Call `guard.succeeded()` **only after the first `query()` or `passage()` call completes**, not right after `EmbedWorker.start()`. Memory peaks during the first inference call rather than at session creation.
- An in-process failure after `begin()` without `succeeded()` also leaves the counter incremented, and an unreadable or unparsable marker counts as `LoadGuardState.interrupted` (`1`).

```dart
import 'dart:io';

import 'package:searchlight_semantic/searchlight_semantic.dart';

Future<EmbedWorker?> openEmbedder({
  required Future<DeviceFacts> Function() readDeviceFacts,
  required String modelDirectory,
  required String supportDirectory,
  required Future<void> Function(E5Model model) downloadModel,
  required Future<bool> Function() confirmRetryAfterCrash,
}) async {
  // 1. Check capability before downloading.
  final beforeDownload = SemanticCapability.check(await readDeviceFacts());
  if (!beforeDownload.isSupported) {
    print(beforeDownload.reason);
    return null;
  }

  Directory(modelDirectory).createSync(recursive: true);
  final model = E5Model(modelDirectory);

  // 2. Download missing or wrong-size files once and verify SHA-256 hashes.
  var haveFiles = true;
  try {
    model.checkSizes();
  } on EmbedException {
    haveFiles = false;
  }
  if (!haveFiles) {
    await downloadModel(model);
    if (!await model.verifyHashes()) {
      for (final path in [model.modelPath, model.tokenizerPath]) {
        final file = File(path);
        if (file.existsSync()) file.deleteSync();
      }
      return null;
    }
  }

  // 3. Re-check with fresh memory readings before every load.
  final beforeLoad = SemanticCapability.check(await readDeviceFacts());
  if (!beforeLoad.isSupported) {
    print(beforeLoad.reason);
    return null;
  }

  // 4. Guard against OS kills during model load and first inference.
  Directory(supportDirectory).createSync(recursive: true);
  final guard = SemanticLoadGuard(supportDirectory);
  switch (guard.state) {
    case LoadGuardState.blocked:
      return null;
    case LoadGuardState.interrupted:
      if (!await confirmRetryAfterCrash()) return null;
    case LoadGuardState.clear:
      break;
  }

  guard.begin();
  try {
    final worker = await EmbedWorker.start(model);
    try {
      await worker.query('warm up');
      guard.succeeded();
      return worker;
    } catch (_) {
      await worker.close();
      rethrow;
    }
  } on EmbedException catch (e) {
    // e.failure says why; text search keeps working.
    print('${e.failure.name}: ${e.message}');
    return null;
  }
}
```

## Embedding, indexing, and hybrid search

Once `EmbedWorker` is running, open Searchlight's `VectorCollection` with `SemanticPageIndex.spec(worker.runtime)`, embed pages book by book with `SemanticPageIndex`, and attach `Retriever.vectors(vectors)` to your `SearchIndex`.

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_pdf/searchlight_pdf.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';

Future<void> indexAndSearch({
  required EmbedWorker worker,
  required PdfPageIndex pdfIndex,
  required String vectorsDirectory,
  required String queryText,
}) async {
  final vectors = VectorCollection.open(
    vectorsDirectory,
    spec: SemanticPageIndex.spec(worker.runtime),
  );
  final indexer = SemanticPageIndex(vectors, worker.passage);

  for (final bookId in pdfIndex.bookIds) {
    await for (final progress in indexer.index(
      bookId,
      pdfIndex.pages(bookId),
      (pages) => pdfIndex.readPages(bookId, pages),
    )) {
      print(
        '${progress.bookId}: ${progress.pagesDone}/${progress.pageCount}'
        '${progress.complete ? ' (done)' : ''}',
      );
    }
  }
  if (vectors.needsRebuild) vectors.finishRebuild();

  final index = SearchIndex([
    pdfIndex.retriever,
    Retriever.vectors(vectors),
  ]);

  final queryVector = await worker.query(queryText);
  final result = index.search(
    Query.parse(queryText),
    vector: queryVector,
    merge: const HybridMerge(),
    limit: 20,
  );

  for (final hit in result.hits) {
    final source = hit.vectorOnly ? 'meaning only' : 'text';
    print('${hit.id} ($source) matches=${hit.matches}');
  }
  print(
    'text by book: ${result.countsByGroup}, '
    'meaning-only by book: ${result.vectorOnlyByGroup}',
  );
}
```

`SemanticPageIndex` does not depend on `searchlight_pdf`. Without `PdfPageIndex`, pass any ascending `List<int>` of page numbers and a `PageBatchReader` (`Map<int, String> Function(List<int> pages)`) that reads stored text for each batch from a `DiskCollection` or another store.

### `EmbedWorker` contracts

- **Session configuration.** `EmbedWorker.start(model, {int threads = 2})` spawns a dedicated isolate (`embed-worker`), loads `tokenizer.e5tk`, and opens one ONNX Runtime session on the CPU execution provider with `threads` intra-op threads, 1 inter-op thread, CPU memory arena enabled, memory pattern disabled, and spin-waiting off (`spinning: true` turns it on). On the Nothing A142, 2 threads embed a page in about half the time of 1 thread for the same CPU time per page, and spin-waiting made no measurable difference to page time or CPU time.
- **Query priority.** Only one ONNX call executes at a time. Waiting `query()` calls always run before waiting `passage()` calls, so a user search during background indexing waits at most for the single page currently executing.
- **Prefixes, truncation, and vectors.** `query(text)` prepends `'query: '` and `passage(text)` prepends `'passage: '`. Inputs longer than 512 tokens (including `<s>`, `</s>`, and the prefix) are truncated. Each call returns a mean-pooled, L2-normalized `Float32List` of length `E5Model.dims` (`384`).
- **Failures.** Every error completes the returned `Future` with `EmbedException(failure, message)` where `failure` is one of `EmbedFailure.missingFile`, `wrongSize`, `runtime`, `workerExited`, or `closed`.
- **Closing and idle release.** `await worker.close()` immediately fails waiting calls with `EmbedFailure.closed`, waits for any running call to finish, releases the ONNX Runtime session, and ends the isolate. Later calls fail with `EmbedFailure.closed`. Releasing the worker after an idle period (such as 2 minutes without searches or indexing) reclaims most of the model's memory on both Android and iOS.
- **Runtime identity.** `worker.runtime` returns `<version>+<commit>` from ONNX Runtime (for example, `1.31.1+6af1a93` on iOS, `1.31.1+41d4d61f1` on Android, `1.31.1+41d4d61` on macOS). Vectors are comparable only within one runtime build and CPU kernel path.

### `SemanticPageIndex` and `VectorCollection` lifecycle

- **Resumable 32-page batches.** `SemanticPageIndex.batchSize` is fixed at `32`. Each batch commits via `VectorCollection.putBatch` (including empty batches; an empty book commits batch `0` so it can finish) and emits a `SemanticProgress` event (`bookId`, `pagesDone`, `pageCount`, `complete`). Once every batch is committed, `finishGroup` merges the book's batches and emits one final event with `complete == true`. A crash, error, or cancellation loses at most the batch in progress; calling `index()` again resumes from committed batches.
- **Pause, resume, and cancel.** `pause()` holds every running `index()` stream after the page currently being embedded; `resume()` continues. Cancelling the stream subscription (whether running or paused) stops after the current page and drops the uncommitted batch in progress.
- **Complete and replaced books.** `index()` leaves an already-complete group untouched and emits one `complete == true` event without calling `read` or `embed`. When a book is deleted or replaced, call `vectors.removeGroup(bookId)` before indexing it again.
- **Spec changes and rebuilds (`needsRebuild`).** `SemanticPageIndex.spec(worker.runtime)` builds the `VectorSpec` (`model: 'multilingual-e5-small'`, `modelSha256`, `tokenizerSha256`, `runtime`, `dims: 384`, `windows: 'first512'`, `quantization: 1`). A `VectorCollection` directory written under a different spec (for example, after an ONNX Runtime, model, or tokenizer upgrade) opens empty with `vectors.needsRebuild == true`. Index every book again, then call `vectors.finishRebuild()` to clear `needsRebuild`. Until a book is complete again, search it with text alone.
- **Damaged batches.** If a write discovers a damaged earlier batch and drops it, `index()` makes up to 3 passes to re-embed dropped batches before failing the stream with `StateError`.
- **Memory and concurrent instances.** `VectorCollection` keeps quantized int8 vectors in memory (about 4 MB per 10,000 384-dimensional pages; 396 bytes per row) so `search()` reads memory only, while `open()`, writes, and `refresh()` perform blocking file I/O coordinated by `write.lock`. If another isolate holds its own `VectorCollection` on the same directory, call `vectors.refresh()` to see newly committed batches.

```dart
import 'package:searchlight/searchlight.dart';
import 'package:searchlight_semantic/searchlight_semantic.dart';

Future<void> reindexBookWithControls({
  required VectorCollection vectors,
  required EmbedWorker worker,
  required String bookId,
  required List<int> pages,
  required PageBatchReader readPages,
}) async {
  // index() skips complete groups; remove first when a book changes.
  vectors.removeGroup(bookId);

  final indexer = SemanticPageIndex(vectors, worker.passage);
  final subscription = indexer
      .index(bookId, pages, readPages)
      .listen(
        (progress) => print('${progress.pagesDone}/${progress.pageCount}'),
        onError: (Object error) => print('indexing stopped: $error'),
      );

  // Hold after the current page, then continue.
  indexer.pause();
  indexer.resume();

  // Cancel stops after the current page; committed batches stay on disk.
  await subscription.cancel();
}
```

### Pacing indexing for heat and battery

Indexing a large library takes hours when it is paced, so tell readers so before they turn semantic search on. `IndexingPacer` decides from `DeviceConditions` (thermal state, power saving, battery level, charging) whether indexing runs; `IndexingQueue` decides which book goes next.

| Condition | Rule |
| --- | --- |
| Heat | Pause at `ThermalState.fair` or above (iOS `fair`, Android `THERMAL_STATUS_MODERATE`). Resume only after every reading for `coolDown` (2 minutes) was `nominal` (Android none or light). |
| Power saving | Pause while Low Power Mode or battery saver is on. |
| Battery | Pause under `lowBattery` (20%) when not charging. |
| Order | The open book, then its Set, then recently opened books, then the rest. `bump` moves a group to the front, for example a Set the reader searched before its vectors were ready. |

```dart
final pacer = IndexingPacer();
final queue = IndexingQueue()
  ..order(open: openBook, set: openSet, recent: recentBooks, rest: allBooks);

// On every thermal, power or battery change, and at least every 30 s:
void onDeviceChange(DeviceConditions conditions) =>
    pacer.update(conditions) == null ? indexer.resume() : indexer.pause();

// Read thermal state natively and map it:
// iOS and macOS: ThermalState.apple(ProcessInfo.thermalState.rawValue)
// Android: ThermalState.android(PowerManager.currentThermalStatus)
```

`pause()` holds after the page being embedded, so a pause takes effect within one page. Your app still reads the platform state and schedules background work (`BGProcessingTask`, WorkManager).
### Hybrid search with `SearchIndex`

`SearchIndex` merges text and vector hits when you include `Retriever.vectors(vectors)` (at most one per index, default `kind: 'page'` so IDs `page:<group>:<page>` match `Retriever.pages` and `PdfPageIndex.retriever`) and pass `vector:` to `SearchIndex.search`:

- **Opt-in per search.** Calling `index.search(query)` without `vector:` runs text search alone and ignores `Retriever.vectors`.
- **Reciprocal rank fusion and top-hit protection.** With `vector:`, `SearchIndex` merges the top 200 text hits and top `merge.vectorLimit` (default `50`) vector hits using `1 / (k + textRank) + vectorWeight / (k + vectorRank)` (defaults: `k: 60`, `vectorWeight: 1.0`, `minMargin: double.negativeInfinity`). When `Retriever.pages` finds at least 5 pages (records do not count), the top `merge.protectTop` (default `5`) text hits keep their text ranks so no vector-found or vector-raised page passes them.
- **Vector-only hits and highlights.** `hit.vectorOnly` is `true` for pages brought into the merged window by vectors alone. When a `Retriever.pages` of the same `kind` is in the index, `hit.matches` still marks any query words found in the page's stored text via `Query.ranges`. `result.countsByGroup` and `result.countsByKind` count text hits; `result.vectorOnlyByGroup` counts vector-only hits; `result.total` adds both.
- **Scores and cursors.** Inside the merged first window, `hit.score` is the merged RRF score; past the window, text hits continue with their retriever's own score. A `SearchIndexCursor` from a search with a `vector` must be passed with a `vector` (and vice versa), and throws `StateError` if `VectorCollection` changes (or a text store changes while paging the merged window).
- **Stale UI results.** Because `await worker.query(input)` is asynchronous, guard UI updates with an incrementing search counter so an earlier keystroke never overwrites a newer search (see Searchlight's `example/lib/main.dart`).

## Direct tokenizer use (`E5Tokenizer`)

Most integrations call `EmbedWorker` and do not need `E5Tokenizer` directly. When you do call it directly, load `tokenizer.e5tk` bytes and include the `'query: '` or `'passage: '` prefix in the string passed to `encode`:

```dart
import 'dart:io';

import 'package:searchlight_semantic/searchlight_semantic.dart';

void encodeDirectly(String tokenizerPath) {
  final tokenizer = E5Tokenizer.read(File(tokenizerPath).readAsBytesSync());
  final queryIds = tokenizer.encode('query: how far can a character jump');
  final passageIds = tokenizer.encode(
    'passage: A character jumps up to 10 feet.',
  );
  print('query=${queryIds.length} tokens, passage=${passageIds.length} tokens');
}
```

- `E5Tokenizer.read` views the byte buffer in place (copying only if `bytes.offsetInBytes % 8 != 0`) and throws `FormatException` for invalid magic, version, or layout.
- `encode` matches added tokens (`<s>`, `<pad>`, `</s>`, `<unk>`, `<mask>`) before normalization, applies SentencePiece's `Precompiled` double-array trie normalizer, collapses repeated ASCII spaces, splits on Metaspace (`▁`), runs unigram Viterbi with fused unknowns, wraps the result in `<s>` (`0`) and `</s>` (`2`), and truncates to `E5Tokenizer.maxTokens` (`512`).
- Parity: `E5Tokenizer` produces exact token IDs matching Hugging Face `tokenizers` 0.22.1 across all 14,651 public parity texts in `test/parity/fixtures.json.gz` (29,302 query and passage encodings across SRD 5.1, Fate Core SRD, 54 UDHR languages, evaluation questions, edge cases, and a 7,265-token truncation case) and across 10,619 private library pages (M4 Mac mini, AOT: 0.28 ms p50 per page).
- To build `tokenizer.e5tk` from `tokenizer.json` (refuses any other tokenizer pipeline):

```bash
tool/parity/fetch_tokenizer.sh
dart run tool/tokenizer/compact.dart test/parity/.cache/tokenizer.json tokenizer.e5tk
```

## Device measurements

Measured on 2026-12-10 with `fonnx` 1.4.0, release builds of the repository's device bench (`example/`), the pinned int8 model, and 300 real book pages (181 at the 512-token limit), 5 runs per phone on the charger at 100% battery. Full methodology and raw logs: [`spike/sem-4/README.md`](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-4/README.md) and [`spike/sem-f/README.md`](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-f/README.md).

| Metric | iPhone 14 Pro (iOS 27.2.1, thermal nominal) | Nothing A142 (Android 16, thermal light) |
| --- | --- | --- |
| Page embed p50 / p90 (300 pages, 5 runs) | 90.8 / 97.0 ms | 225.5 / 241.0 ms |
| Idle query embed p50 | 2.5 ms | 5.2 ms |
| Query during indexing (median of per-run maxima) | 80 ms (range 64–88 ms) | 237 ms (range 208–247 ms) |
| Worker load / first embed | 159 / 86 ms | 357 / 209 ms |
| Added peak memory over open-PDF baseline | 311 MB (`phys_footprint`) | 244 MB (`VmHWM`) |
| Memory above baseline after `close()` at 0 / 10 / 30 s | +183 / +44 / +29 MB (30 s range +26 to +83 MB; within 2 s under pressure) | +56 / +53 / +53 MB |
| Compact tokenizer load (3 runs) | 14.5 ms, +10 MB | 22.2 ms, +11 MB |
| `tokenizer.json` via `jsonDecode` (3 runs) | 170 ms, +140 MB | 505 ms, +100 MB |
| Longest UI isolate gap (16 ms timer) | 21.6 ms (none over 50 ms) | 26.8 ms (none over 50 ms) |
| Cosine vs Python ORT 1.31.1 (`mlas.disable_kleidiai=1`, 1,500 vectors) | min 1.000000 (`1.31.1+6af1a93`) | min 1.000000 (`1.31.1+41d4d61f1`) |

Over the whole 10,619-page library ([`spike/sem-ex/README.md`](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-ex/README.md), on the charger), the iPhone 14 Pro indexed every page in 19 to 21 minutes. It reached thermal state serious after about 11 minutes, and page time rose from p50 94 ms (nominal) and 105 ms (fair) to 144 ms (serious); peak memory over the opened page index was 379 MB. Query embedding plus a scan of 10,619 vectors took p50 10 to 11 ms. Plan background indexing around thermal state on phones.

Paced with `IndexingPacer` ([`spike/throttled/README.md`](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/README.md), on the charger), the Nothing A142 indexed a 46-page book in 9.3 s from a cold start and 9,159 pages in 40 minutes (13,734 pages per hour) without passing thermal status light on its own. With moderate injected for 60 s, it paused within one page and resumed 2 minutes after the first light reading.

Do not compare the two peak-memory columns directly: iOS `phys_footprint` counts compressed memory against the app, while Android `VmHWM` counts resident pages only and excludes zram swap.

On an M4 Mac mini over 10,619 stored page vectors (200 queries, query embedding plus `SearchIndex.search` with default `HybridMerge`), hybrid search latency measured p50 **9.0 ms**, p90 **11.9 ms**, max **14.9 ms**.

## Examples and development

- **Working Flutter app.** See Searchlight's [Flutter example app](https://github.com/Jason-Holt-Digital/searchlight/tree/main/example) (`lib/src/meaning_io.dart`, `lib/src/meaning_web.dart`, and `lib/src/library.dart`) for an end-to-end integration of `searchlight`, `searchlight_pdf`, and `searchlight_semantic` on macOS with text-only fallback on the web.
- **Repository `example/` directory.** The `example/` app in this repository (`semf_bench`) is an internal device benchmark harness for iOS, Android, and macOS, not a sample app.

### Running package tests

Worker tests require the pinned model files and Python ONNX Runtime reference vectors:

```bash
tool/parity/fetch_tokenizer.sh
tool/embed/fetch_model.sh
uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with numpy \
  python tool/embed/reference.py test/.cache/model/model_quantized.onnx test/.cache/reference.json
dart test
```

On an Apple silicon Mac with SME, compare Mac against Mac with the command above; to generate reference vectors matching phone int8 kernels, append `mlas.disable_kleidiai=1` to the `reference.py` command.

## Out of scope

- **Model hosting, downloading, and UI.** Your app chooses the host, manages download progress and network checks, and owns opt-in settings and crash-retry prompts.
- **Native device-fact collection.** Your app reads OS version, CPU architecture, and memory figures natively to populate `DeviceFacts`.
- **Reading device state and scheduling background work.** Your app reads thermal state, battery and power saving natively for `IndexingPacer`, and schedules background tasks.
- **Other models and multi-window chunking.** This package pins `multilingual-e5-small` int8 and embeds only the first 512 tokens of each page (`windows: 'first512'`).
- **Web inference.** Use `searchlight` text search (and optional `VectorCollection.memory`) on the web.

## License

Apache License 2.0. See [LICENSE](LICENSE).
