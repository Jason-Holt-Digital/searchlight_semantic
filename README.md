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
| Pace indexing and order the books | `IndexingPacer`, `DeviceConditions`, `ThermalState`, `PauseReason`, `IndexingQueue` | Pauses for low memory, heat, power saving and low battery with a 2-minute cool-down; indexes the open book, its Set and recent books first |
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
  searchlight_semantic: ^0.2.0
```

Or add them from the command line:

```bash
dart pub add searchlight searchlight_semantic

# or in a Flutter project
flutter pub add searchlight searchlight_semantic
```

If you index PDF pages, also add [`searchlight_pdf`](https://pub.dev/packages/searchlight_pdf) for `PdfPageIndex`. `SemanticPageIndex` does not depend on `searchlight_pdf` and accepts any `PageBatchReader` callback.

## Model files (not bundled)

`E5Model` expects four pinned files in one directory (136,411,227 bytes, about 136 MB). `E5Model.files` lists them as `(name, bytes, sha256)` records:

| Constants | File name | Bytes | SHA-256 |
| --- | --- | --- | --- |
| `E5Model.modelFile`, `modelBytes`, `modelSha256` | `model.onnx` | `633292` | `3c4191517ee97b6721d6b2a6847452dfa90bb08d028793fc400fd84b9975c222` |
| `E5Model.weightsFile`, `weightsBytes`, `weightsSha256` | `model.onnx.data` | `127860736` | `99a98b9ad7c53cfb265878082e13c12c754a39c250c92f725e8c92027eaef8e4` |
| `E5Model.tokenizerFile`, `tokenizerBytes`, `tokenizerSha256` | `tokenizer.e5tk` | `7916095` | `f506f58211e106df29344ebb12ac760c962e03cacb60bd8a44d51b90b3952600` |
| `E5Model.licenseFile`, `licenseBytes`, `licenseSha256` | `LICENSE` | `1104` | `904dc4d8749877f1dba1cda48200d2462dccbeb7c134d5e4ef6fa75e0198c8fe` |

Provenance of the pinned files:

- **`model.onnx` and `model.onnx.data`**: `Xenova/multilingual-e5-small` `onnx/model_quantized.onnx` at revision `761b726dd34fb83930e26aab4e9ac3899aa1fa78` (SHA-256 `E5Model.sourceModelSha256`), split by `tool/model/split.py` into the graph and its weights as ONNX external data, each weight on a 64 KiB boundary. ONNX Runtime memory-maps aligned external data, so the weights stay pages backed by the file instead of a 118 MB copy on the heap (see "Memory" under Performance). The vectors are the same as the single file's, so `SemanticPageIndex.spec` keeps naming the single file's hash and vectors written by 0.1.0 stay valid. Reproduce with `uv run --no-project --python 3.12.16 --with onnx==1.23.2 python tool/model/split.py model_quantized.onnx OUT_DIR`.
- **`tokenizer.e5tk`**: Published on GitHub Releases at [`tokenizer-e5-small-v1`](https://github.com/Jason-Holt-Digital/searchlight_semantic/releases/tag/tokenizer-e5-small-v1). You can also build it reproducibly from `intfloat/multilingual-e5-small` `tokenizer.json` at revision `614241f622f53c4eeff9890bdc4f31cfecc418b3` (SHA-256 `0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39`) using `tool/tokenizer/compact.dart`.
- **`LICENSE`**: the MIT license of microsoft/unilm, which `intfloat/multilingual-e5-small` declares (`tool/model/e5-small.LICENSE`).

The four files travel as one archive, `e5-small-v2.tar.gz` (84,434,332 bytes, SHA-256 `3d383ae6e72d387cbc7a69bbebc198c5487e5bd9df303138d10654428f778c2e`), which `tool/model/build_archive.py` writes byte for byte. It is public on Hugging Face at a pinned commit:

```text
https://huggingface.co/jasonholtdigital/searchlight-e5-small/resolve/76ac69575a933f22f1afb1c856f7493814a9e5e9/searchlight/e5-small/v2/e5-small-v2.tar.gz
```

Your app chooses where to host and how to download it (your own CDN or object store, or the URL above). Unpack only the four known names into the model directory, streaming each file to disk so a phone never holds the weights in memory.

Verification rules:

- Unpack into a staging directory, call `await E5Model(staging).verifyHashes()`, and only then move the directory into place, so a directory with its final name has always passed the check. Delete the staging directory and the archive and retry if it returns `false`.
- Do not call `verifyHashes()` on every launch: it streams all 136 MB. `EmbedWorker.start(model)` calls `model.checkSizes()` automatically, checking that every file exists with its exact size and failing with `EmbedFailure.missingFile` or `EmbedFailure.wrongSize` otherwise.
- Apps that installed 0.1.0's single `model_quantized.onnx` must download the new files once. Their vectors stay valid.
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
| Available memory — iOS | `>= 400` MiB | `os_proc_available_memory() >> 20` | Remaining headroom under iOS's per-app memory limit (about 3.07 GB on the tested iPhone 14 Pro; other apps' memory does not count against this limit). On the iPhone 14 Pro, model load plus 300 pages survived 10 of 10 runs at 230 to 426 MiB available and was killed by iOS during load 2 of 2 times at 170 and 196 MiB. That workload added 311 MiB of peak over the app just before the load. Full indexing (page index, batches, vectors) added 379 MiB over the app with the page index already open, and 403 MiB over app start, counting the 24 MiB the open page index takes. The floor takes the larger: the lowest survivor plus 92 MiB plus about 70 MiB of margin. A full-indexing sweep with the split model (0.2.2) killed runs only at 80 MiB or less before the load, and the lowest survivor loaded with 110 MiB, so 400 MiB now leaves room for the reader's own pages and rendering while indexing runs. |
| Available memory — Android | `>= 650` MiB (plus `lowMemory == false`) | `ActivityManager.MemoryInfo.availMem >> 20` | System-wide available memory. On the Nothing A142 (7.4 GB RAM, 4 GB zram swap), 600 MiB was the lowest tested level with zero kills for model load plus 300 pages (6 of 6 survived at 578 to 806 MiB; 8 of 10 died between 73 and 491 MiB). Full indexing adds up to 39 MiB more (275 against 236 MiB `VmHWM`), which sets 650 MiB. A full-indexing sweep with the split model (0.2.1) killed runs that loaded with 477 to 565 MiB, so it stays. The floor sits well above the resident peak because full zram swap causes `availMem` to overstate free memory. |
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
      for (final (name, _, _) in E5Model.files) {
        final file = File('${model.directory}/$name');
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

- **Session configuration.** `EmbedWorker.start(model, {int threads = 2})` spawns a dedicated isolate (`embed-worker`), loads `tokenizer.e5tk`, and opens one ONNX Runtime session on the CPU execution provider with `threads` intra-op threads, 1 inter-op thread, CPU memory arena enabled, memory pattern disabled, and spin-waiting off (`spinning: true` turns it on). ONNX Runtime memory-maps the weights in `model.onnx.data`; turning the arena off, turning the memory pattern on, or turning weight prepacking off each used as much or more memory on a Mac. On the Nothing A142, 2 threads embed a page in about half the time of 1 thread for the same CPU time per page. On the iPhone 14 Pro, 2 threads take 0.6 times as long as 1 thread and use about 18% more CPU time per page. Spin-waiting made no measurable difference on either phone.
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

Indexing a large library takes hours when it is paced, so tell readers so before they turn semantic search on. `IndexingPacer` decides from `DeviceConditions` (free memory, thermal state, power saving, battery level, charging) whether indexing runs; `IndexingQueue` decides which book goes next.

| Condition | Rule |
| --- | --- |
| Memory | Pause under `minAvailableMemoryMb` (pass `SemanticCapability.minIndexingMemoryMb[platform]`; iOS 50 MB, Android 400 MB, desktop unset) or while Android reports `lowMemory`. Resume as soon as memory is back. Close the worker during the pause, so the next load waits for `SemanticCapability.check`. |
| Heat | Pause at `ThermalState.fair` or above (iOS `fair`, Android `THERMAL_STATUS_MODERATE`). Resume only after every reading for `coolDown` (2 minutes) was `nominal` (Android none or light). |
| Power saving | Pause while Low Power Mode or battery saver is on. |
| Battery | Pause under `lowBattery` (20%) when not charging. |
| Order | The open book, then its Set, then recently opened books, then the rest. `bump` moves a group to the front, for example a Set the reader searched before its vectors were ready. |

```dart
final pacer = IndexingPacer(
  minAvailableMemoryMb: SemanticCapability.minIndexingMemoryMb[platform],
);
final queue = IndexingQueue()
  ..order(open: openBook, set: openSet, recent: recentBooks, rest: allBooks);

// On every memory, thermal, power or battery change, and at least every 30 s:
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

## Performance

Every number below comes from a committed result file, linked from its row. Phones ran release builds of this repository's bench app (`example/`) with `fonnx` 1.4.0 and ONNX Runtime 1.31.1, on the charger, with the screen kept on by the app. Result files hold timings, memory, book slugs and page counts only, never book text. The private library is 10,619 pages from 229 PDFs. "Estimate" marks a number that was computed, not run.

Not run:

- **Battery cost per 1,000 pages:** every phone stayed on its charger for every run.
- **Windows and Linux devices:** no machine was used. Linux x64 runs the unit tests in CI only.
- **Intel Macs:** unsupported, because `fonnx` ships no `macos-x64` library.
- **Anything on battery**, the Wacom DTHA116 tablet, and the 2 GB emulator after SEM-F.

### Indexing time for large libraries

Tell readers that large libraries may take several hours. Paced by `IndexingPacer` over 40 minutes with the app in front, the phones indexed the pages per hour below. At those rates a 10,000-page library takes 45 minutes to an hour on the charger (estimate); background time on a phone is shorter and comes in pieces, so plan for several hours.

| Device | Start | Pages per hour | Pauses for heat | Peak heat | Result |
| --- | --- | --- | --- | --- | --- |
| iPhone 14 Pro, iOS 27.2.1 | nominal, after 20 min idle; first pause at 4.2 min | 13,734 (41,190 while running) | 9, 2.8 to 3.2 min each, 26.7 of 40 min | fair | [paced, cold](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/iphone14pro/paced-40-2-mythic-magazine-066-1796941987434.json) |
| iPhone 14 Pro, iOS 27.2.1 | nominal, after 17 min of other runs | 9,680 (42,231 while running) | 10, 2.8 to 3.3 min each, 30.8 of 40 min | fair | [paced, warm](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/iphone14pro/paced-40-2-mythic-magazine-066-1796938357438.json) |
| Nothing A142, Android 16 | status light | 13,734 (14,780 while running) | 1, 2.8 min | moderate for 1 min, light otherwise | [paced](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/a142/paced-40-2-mythic-magazine-066-1796909946958.json) |

### Model choice (SL-5 trial)

Five embedding models over the private library; `me5-small` (multilingual-e5-small) was chosen for no worse question as typed, cross-language hits and a phone-sized model. Better / same / worse compares the hybrid top 5 with text search's top 5 on 20 questions. Mac mini M4: Python ONNX Runtime, 300 pages, 1 run, host load 12 to 27 on 10 cores. iPhone 14 Pro, iOS 27.2.1: 300 pre-tokenized pages, 1 run per model, on the charger at 100%, thermal nominal (the `gemma` and `arctic-m2` run ended fair).

| Model | Mac page p50 | iPhone page p50 | As typed | Keyword form | German / Spanish hit in vector top 5 |
| --- | --- | --- | --- | --- | --- |
| `me5-small` (shipped) | 49.5 ms | 98.1 ms | 12 / 8 / 0 | 8 / 8 / 4 | 9 / 11 of 20 |
| `arctic-xs` (snowflake-arctic-embed-xs) | 23.0 ms | 48.9 ms | 11 / 6 / 3 | 8 / 10 / 2 | 1 / 1 |
| `potion-ml` (potion-multilingual-128M) | 0.42 ms | not run | 8 / 9 / 3 | 6 / 8 / 6 | 5 / 9 |
| `gemma` | 168.4 ms | 1,064.6 ms | 14 / 6 / 0 | 10 / 7 / 3 | 17 / 17 |
| `arctic-m2` | 125.7 ms | 493.6 ms | 12 / 7 / 1 | 9 / 9 / 2 | 14 / 18 |

Results: [Mac](https://github.com/Jason-Holt-Digital/searchlight/blob/406c752eddc5abd0188bf4d91a233a3c542deebb/spike/sl5/results/models-macmini.json), [iPhone](https://github.com/Jason-Holt-Digital/searchlight/blob/406c752eddc5abd0188bf4d91a233a3c542deebb/spike/sl5/results/iphone14pro.json). The iPhone `me5-small` run went from 111 to a 425 MB peak (+314 MB) without the tokenizer loaded.

### Memory with the split model (#13)

0.2.0 loads the weights from `model.onnx.data`, which ONNX Runtime memory-maps, instead of 0.1.0's single file, which it copied to the heap. Same pages, same runtime, same vectors: on the Nothing A142, 300 library pages gave a largest difference of 0.0 between the two layouts; on the Mac mini M4, 50 pages gave 0.0. Mac numbers are `phys_footprint` over process start; the A142's are over the reading before the load. Host load on the Mac was 6 to 126 on 10 cores, which slowed the runs; memory stayed within the ranges shown. The A142 was on the charger at 100%, battery 22 to 27 °C.

| Measure | 0.1.0 single file | 0.2.0 split | Runs |
| --- | --- | --- | --- |
| Mac, added peak, load and 300 pages | 386 to 406 MB | 162 to 177 MB | 2 each |
| Mac, right after load | 293 to 313 MB | 58 MB | 2 each |
| A142, anonymous memory peak (`RssAnon`), load and 300 pages | +187 MB | +88 to +90 MB | 4 each |
| A142, `VmHWM`, load and 300 pages | +246 to +247 MB | +188 to +192 MB; the mapped weights count as `RssFile` (+100 MB), which Android can drop under pressure | 4 each |
| A142, `VmHWM` right after load | +246 to +247 MB | +65 to +66 MB | 3 each |

Where the rest goes, on the Mac with 0.1.0 (2 runs each): the tokenizer 11 MB; every library page read through `readPages` 15 to 16 MB; `SemanticPageIndex` over the whole library with a stand-in embedder (page reads, batches, 4 MB of vectors, Dart heap) 26 MB. ONNX Runtime adds 66 to 107 MB over the loaded model once pages of up to 512 tokens run, and nothing more after the first 500 pages of a 2,000-page run. ONNX Runtime options measured against the shipped ones, 300 pages: arena off 425 to 452 MB, memory pattern on 395 to 411 MB, prepacking off 343 to 406 MB, so none was kept. After `close()`, both layouts keep +38 MB of anonymous memory on the A142.

Results: [Mac](https://github.com/Jason-Holt-Digital/searchlight_semantic/tree/main/spike/memory/results/mac), [A142](https://github.com/Jason-Holt-Digital/searchlight_semantic/tree/main/spike/memory/results/a142). Reproduce on a Mac with `dart build cli -t tool/memory/attribute.dart`; on Android with the bench's `ort 300` mode.

### Full indexing under memory pressure (0.2.1)

The out-of-memory sweeps above ran model load and 300 pages. This one ran full indexing with the split model on the Nothing A142 (Android 16, on the charger at 100%, battery 31 to 39 °C): the bench's `oomindex` mode fills the app's own process with incompressible ballast until `availMem` reaches the target, then indexes 1,000 library pages through `SemanticPageIndex`, reading memory every 50 pages. 20 runs, each run's `availMem` at load and outcome:

| Reaction | Survived, `availMem` at load | Killed, `availMem` at load (last reading) |
| --- | --- | --- |
| None | 379, 392, 445, 481, 509, 518, 520, 598, 637 MB (9 runs) | 216, 274 and 417 MB during the load; 477 (284), 492 (324) and 505 (388) MB while indexing |
| Pause under 400 MB and close the worker, load again at 650 MB | 521 MB (no pause needed); 479 and 517 MB stayed paused for 3 minutes, alive | 565 MB, while paused (368) |

At the levels that killed 3 of 4 runs without a reaction (loads at 477 to 509 MB), 2 of 3 runs with it stayed alive. In every pause run the pause came within 28 to 44 pages. Survivors without a reaction also read under 400 MB (189 to 396 MB at their lowest), so `availMem` does not separate the two outcomes; the ballast in the app's own process makes it the first thing the low-memory killer takes, which is harsher than other apps filling memory. `SemanticCapability.minIndexingMemoryMb` is 400 MB on Android from these runs; the load floor stays at 650 MB, because runs that loaded with 477 to 565 MB available were killed.

Results: [A142 sweep](https://github.com/Jason-Holt-Digital/searchlight_semantic/tree/main/spike/memory/results/a142/oom-index) (`summary.txt` from `tool/memory/oom_index_summary.py progress.log`). Reproduce with `tool/run_android.sh SERIAL OUT oomindex TARGET 1000 [400]`.

### Full indexing under memory pressure on iOS (0.2.2)

The same `oomindex` sweep on an iPhone 14 Pro (Holtnet, iOS 27.2.1, release build, on the charger, thermal nominal to fair), with ballast filled until `os_proc_available_memory` reached the target. The app's limit was about 3,071 MB of `phys_footprint`, and iOS kills the app when it reaches it, so in-process ballast is the same pressure Jetsam applies. 18 runs of 1,000 library pages, available memory before the load and outcome:

| Reaction | Survived, available before load (lowest while indexing) | Killed, available before load (last reading) |
| --- | --- | --- |
| None | 110 (28), 138 (61), 141 (60), 144 (60), 174 (96), 200 (124), 300 (221), 399 (317) MB (8 runs) | 13, 40 and 49 MB during the load; 73 (8), 78 (1) and 80 (9) MB while indexing |
| Pause under 50 MB and close the worker | 73, 74, 74 and 110 MB: each paused within 50 pages and stayed paused for 3 minutes, alive (67 to 100 MB after closing) | none |

The load adds about 37 MB and indexing about 40 MB more, so a run needs about 80 MB over the app; it died only when available memory reached 1 to 10 MB. At the levels that killed 3 of 3 runs while indexing (73 to 80 MB), 4 of 4 runs with the pause stayed alive. `SemanticCapability.minIndexingMemoryMb` is 50 MB on iOS from these runs. The iOS load floor stays at 400 MB: the lowest survivor loaded with 110 MB, and the floor also has to cover the reader's own pages and rendering while indexing runs.

Added peak while indexing, same app and pages (`index 1000`, `phys_footprint` lifetime peak over the opened page index): 0.1.0's single file +356 and +377 MB (peak 418 and 420 MB); 0.2.0's split files +139 and +153 MB (peak 195 and 196 MB).

Results: [iPhone sweep](https://github.com/Jason-Holt-Digital/searchlight_semantic/tree/main/spike/memory/results/iphone/oom-index), [indexing peak](https://github.com/Jason-Holt-Digital/searchlight_semantic/tree/main/spike/memory/results/iphone/index). Reproduce with `tool/run_ios.sh UDID OUT oomindex TARGET 1000 [50]`.
### Memory and out-of-memory thresholds (SEM-F, SEM-4)

These ran 0.1.0's single model file.
These sweeps ran model load and 300 pages. With the extra memory of full indexing (SEM-EX and SEM-PACE, below), they set the thresholds in `SemanticCapability`. Added peak is over a baseline with a PDF open; iOS reads `phys_footprint`, Android `VmHWM`, so do not compare the columns.

| Device | Runs and conditions | Added peak, arena on / pattern off | Survived load at | Killed at | Result |
| --- | --- | --- | --- | --- | --- |
| iPhone 14 Pro, iOS 27.2.1 | 5 runs; charger 100%; nominal to fair | 294 MB (range 294 to 295) | about 300 MB available (2 of 2) | about 140 MB (2 of 2) | [aggregate](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-f/results/aggregate.txt) |
| iPhone 14 Pro, iOS 27.2.1 (SEM-4 sweep, 300 pages) | 12 runs from 450 down to 200 MB; charger 100%; nominal to serious | 311 MB (range 310 to 312; 5 bench runs) | 230 to 426 MB (10 of 10) | 170 and 196 MB (2 of 2) | [sweep](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-4/results/iphone/oom/oom-sweep.txt) |
| Nothing A142, Android 16 | 6 bench and 16 sweep runs; charger 8 to 23%; thermal none to light | 236 MB (range 231 to 240) | `availMem` 578 to 806 MB (6 of 6) | 8 of 10 runs between 73 and 491 MB | [sweep](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-f/results/android-a142/oom-sweep.txt) |
| 2 GB emulator, API 33 | 3 runs; host load 8 to 19 on 10 cores | 242 MB (range 241 to 243) | down to 49 MB (9 of 9) | never | [aggregate](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-f/results/aggregate.txt) |

### Tokenizer parity and speed (SEM-3)

`E5Tokenizer` gives Hugging Face `tokenizers` 0.22.1's exact ids on every text checked.

| Device | Runs and conditions | Exact ids | Load | Encode per page | Result |
| --- | --- | --- | --- | --- | --- |
| Mac mini M4, macOS 27.2.1 | 5 AOT runs; host load 3.0 to 3.5 on 10 cores | 10,619 of 10,619 private pages, each run | 3.06 ms | p50 0.281 ms, p99 0.799 ms | [sem3](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/tool/parity/results/sem3-macmini-2026-12-10.json) |
| CI, Linux x64 | every push | 14,651 public texts, 29,302 encodings | — | — | [fixtures](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/test/parity/parity_test.dart) |
| iPhone 14 Pro, iOS 27.2.1 | 3 runs; charger 100%; nominal | 300 of 300 pages | 14.5 ms, +10 MB | p50 0.4 ms | [aggregate](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-4/results/aggregate.txt) |
| Nothing A142, Android 16 | 3 runs; charger 100%; light | 300 of 300 pages | 22.2 ms, +11 MB | p50 1.0 ms | [aggregate](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-4/results/aggregate.txt) |

### `EmbedWorker` on phones (SEM-4)

300 pages queued at once, 5 runs per phone, on the charger at 100%.

| Metric | iPhone 14 Pro, iOS 27.2.1, nominal | Nothing A142, Android 16, light |
| --- | --- | --- |
| Page embed p50 / p90 | 90.8 / 97.0 ms | 225.5 / 241.0 ms |
| Query sent during indexing, median of per-run maxima | 80 ms (range 64 to 88) | 237 ms (range 208 to 247) |
| Idle query p50 | 2.5 ms | 5.2 ms |
| Worker load / first embed | 159 / 86 ms | 357 / 209 ms |
| Memory above baseline after `close()`, 0 / 10 / 30 s | +183 / +44 / +29 MB | +56 / +53 / +53 MB |
| Cosine against Python ONNX Runtime with KleidiAI off, 1,500 vectors | min 1.000000 | min 1.000000 |
| Longest UI isolate gap | 21.6 ms | 26.8 ms |

Result: [aggregate](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-4/results/aggregate.txt) and the [SEM-4 notes](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-4/README.md).

### Indexing on the Mac (SEM-5)

`tool/index_corpus.dart`, 2 threads, ONNX Runtime `1.31.1+41d4d61`.

| Device | Runs and conditions | Pages | Time | Pages per second | RSS | Result |
| --- | --- | --- | --- | --- | --- | --- |
| Mac mini M4, macOS 27.2.1 | 1 run; host load 8.6 to 10.0 on 10 cores, so close to inconclusive | 10,619 | 668 s | 15.9 | 134 to 493 MB | [index](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/tool/embed/results/sem5-macmini-index-2026-12-10.json) |

The vectors' top 5 matched a one-page-per-call Python reference in 200 of 200 places ([check](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/tool/embed/results/sem5-macmini-check-2026-12-10.json)).

### Quality against text search (SEM-6)

The shipped `HybridMerge` defaults (`vectorWeight` 1, `protectTop` 5, no floor) against text search alone, over vectors built on the Mac mini. Text search's MRR is 0.583; the default's is 0.715 ([tune](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/tool/searchbench_semantic/results/tune.json), [held-out](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/tool/searchbench_semantic/results/heldout.json)).

| Question set | Questions | Hybrid against text | Notes |
| --- | --- | --- | --- |
| English, as typed | 20 | 9 better, 11 same, 0 worse | `protectTop` 3 gives 10 / 10 / 0 |
| English, rules keyword | 20 | 0 better, 20 same, 0 worse | `protectTop` 3 gives 4 / 16 / 0 |
| German | 20 | relevant page in top 5 for 8 (text: 0) | the same at every setting without a floor |
| Spanish | 20 | relevant page in top 5 for 14 (text: 0) | the same at every setting without a floor |
| Held out, written before tuning | 20 (15 English; French, Italian, Portuguese) | 11 better, 9 same, 0 worse | |
| No answer in the library | 10 | 9 show a vector-only page in the top 5 | a score floor is the open option |

Hybrid query latency, including the query embedding: p50 9.0 ms, p90 11.9 ms, max 14.9 ms over 200 queries and 10,619 vectors on the Mac mini M4 ([perf](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/tool/searchbench_semantic/results/perf.json); host load not recorded in the file).

### Continuous full-library runs (SEM-EX)

`SemanticPageIndex` over the whole library with no pacing, then 120 timed queries. This is the worst case for heat; real use is paced (above).

| Device | Runs and conditions | Pages, time | Page p50 / p90 | Query plus scan p50 / p90 | Added peak memory | Result |
| --- | --- | --- | --- | --- | --- | --- |
| iPhone 14 Pro, iOS 27.2.1 | run 1; charger 100%; nominal to serious | 10,619 in 19.3 min | 132.2 / 145.1 ms | 9.9 / 12.0 ms | 361 MB | [run 1](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-ex/results/ios-run1/index-1796902045937.json) |
| iPhone 14 Pro, iOS 27.2.1 | run 2; charger 100%; started 2 min after run 1, nominal to serious | 10,619 in 20.9 min | 143.7 / 152.9 ms (nominal 93.8, fair 105.3, serious 143.9 p50) | 10.9 / 13.0 ms | 379 MB | [run 2](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-ex/results/ios-run2/index-1796903523332.json) |
| Nothing A142, Android 16 | 1 run; charger 100%; light | 600 in 2.1 min | 236.8 / 243.3 ms | 5.8 / 7.8 ms at 600 vectors | 269 MB `VmHWM` | [run](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/sem-ex/results/android/index-600-1796901010472.json) |

### Paced indexing (SEM-PACE)

`IndexingPacer` and `IndexingQueue` on real use: the time to index the book a reader opens, a 40-minute paced run, the thread choice, and queries while indexing. Each mode waits for the cool state (iOS nominal, Android light or below) before each timed run. Notes: [`spike/throttled/README.md`](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/README.md).

| Check | iPhone 14 Pro, iOS 27.2.1 | Nothing A142, Android 16 |
| --- | --- | --- |
| Time to index one opened book (46 pages), median of 5 | 4.0 s (range 3.8 to 4.1): pass, gate 10 s | 9.3 s (range 8.9 to 9.6): pass, gate 20 s |
| 40-minute paced run | From cold: 13,734 pages per hour, 9 heat pauses, peak fair: pass. From warm: 9,680 pages per hour, 10 heat pauses, peak fair: pass. Gate: never past fair | 13,734 pages per hour, never past light on its own: pass |
| Query embed plus scan while indexing, p50 / p90 / max | 61.3 / 106.4 / 112.1 ms (52 queries, cold run); 50.6 / 97.6 / 114.2 ms (37, warm run) | 150.6 / 263.6 / 314.6 ms (148 queries) |
| Page p50: 2 threads, spinning off (shipped) | 101.7 ms (range 99.8 to 104.0) | 244.1 ms (range 242.6 to 308.6) |
| Page p50: 1 thread | 168.1 ms (range 164.9 to 169.8) | 458.9 ms (range 456.4 to 465.2) |
| CPU per page: 2 threads / 1 thread | 184.1 / 156.3 ms | 445.4 / 446.2 ms |
| Spinning on against off | no measurable difference | no measurable difference |
| Added peak memory | 350 and 354 MB `phys_footprint` (peak 412 MB) | 257 and 275 MB `VmHWM` (peaks 475 and 477 MB) |

Thread and open-book runs: 5 rounds each, on the charger. iPhone [threads](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/iphone14pro/threads-300-5-1796935882668.json), [open book](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/iphone14pro/openbook-mythic-magazine-066-5-2-1796935955846.json); A142 [threads](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/a142/threads-300-5-1796907439377.json), [open book](https://github.com/Jason-Holt-Digital/searchlight_semantic/blob/main/spike/throttled/results/a142/openbook-mythic-magazine-066-5-2-1796907540835.json).

Added peak memory with the whole feature running (page index, batch in progress, vectors) is higher than the model alone (iPhone 311 MB, A142 244 MB in SEM-4). The available-memory floors in "Capability checks and memory thresholds" cover the whole feature. Cutting this memory is tracked in [#13](https://github.com/Jason-Holt-Digital/searchlight_semantic/issues/13).

## Examples and development

- **Working Flutter app.** See Searchlight's [Flutter example app](https://github.com/Jason-Holt-Digital/searchlight/tree/main/example) (`lib/src/meaning_io.dart`, `lib/src/meaning_web.dart`, and `lib/src/library.dart`) for an end-to-end integration of `searchlight`, `searchlight_pdf`, and `searchlight_semantic` on macOS with text-only fallback on the web.
- **Repository `example/` directory.** The `example/` app in this repository (`semf_bench`) is an internal device benchmark harness for iOS, Android, and macOS, not a sample app.

### Running package tests

Worker tests require the pinned model files and Python ONNX Runtime reference vectors:

```bash
tool/parity/fetch_tokenizer.sh
tool/embed/fetch_model.sh
uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with numpy \
  python tool/embed/reference.py test/.cache/source/model_quantized.onnx test/.cache/reference.json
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
