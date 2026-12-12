# Changelog

## [0.2.2] - 2026-12-12

### Added

- `SemanticCapability.minIndexingMemoryMb`: iOS 50 MB, from a
  full-indexing out-of-memory sweep on an iPhone 14 Pro with the split
  model. Pausing there and closing the worker kept 4 of 4 runs alive at
  levels that killed 3 of 3 without it.

### Unchanged

- The iOS load floor stays at 400 MB; the lowest run that survived full
  indexing loaded with 110 MB available.

## [0.2.1] - 2026-12-12

### Added

- Indexing pauses when memory runs low. `DeviceConditions` carries
  `availableMemoryMb` and Android's `lowMemory`; `IndexingPacer` takes
  `minAvailableMemoryMb` and returns `PauseReason.lowMemory` under it or
  when `lowMemory` is set. The pause ends as soon as memory is back; close
  the worker during it, so loading again waits for
  `SemanticCapability.minAvailableMemoryMb`. `PauseReason.lowMemory` is a
  new last value; exhaustive switches over `PauseReason` need a case.
- `SemanticCapability.minIndexingMemoryMb`: Android 400 MB, from
  full-indexing out-of-memory sweeps on a Nothing A142 with the split
  model. Other platforms are not measured and have no entry.
- Example bench mode `oomindex TARGET PAGES [PAUSE]`: full indexing under
  memory pressure, optionally pausing and closing the worker under PAUSE.

### Unchanged

- The available-memory floors for a load. The full-indexing sweep killed
  runs that loaded with 477 to 565 MB available, so Android stays at 650 MB.

## [0.2.0] - 2026-12-12

### Changed

- **Breaking:** `E5Model` pins the model as two files, the graph
  `model.onnx` and its weights `model.onnx.data` (ONNX external data, each
  weight on a 64 KiB boundary), plus `tokenizer.e5tk` and `LICENSE`.
  ONNX Runtime memory-maps the weights instead of copying them: on a
  Nothing A142, anonymous memory over 300 pages falls from +187 to +88 MB
  and the load spike from +247 to +65 MB `VmHWM`; on a Mac the added peak
  falls from 386–406 to 162–177 MB. `E5Model.files` lists every pinned
  file; `checkSizes` and `verifyHashes` check all four.
- The files ship as `e5-small-v2.tar.gz`, public on Hugging Face at
  `jasonholtdigital/searchlight-e5-small`. `tool/model/split.py` and
  `tool/model/build_archive.py` rebuild them byte for byte from the
  Xenova export.

### Kept

- Vectors are unchanged. `SemanticPageIndex.spec` names
  `E5Model.sourceModelSha256`, the hash of 0.1.0's single model file, so
  vectors written by 0.1.0 open without a rebuild. Apps download the new
  files once.

### Added

- `tool/memory/attribute.dart`: where indexing memory goes on a Mac.
## [0.1.0] - 2026-12-11

### Added

- `E5Tokenizer`: multilingual-e5-small's tokenizer in Dart, with the same
  ids as Hugging Face `tokenizers`, read from a compact file that
  `tool/tokenizer/compact.dart` writes from `tokenizer.json`.
- `EmbedWorker`: multilingual-e5-small on a worker isolate through fonnx,
  one text per ONNX call, queries before passages, mean pooling and L2
  normalization; every failure comes back as an `EmbedException`.
- `E5Model`: the pinned model and tokenizer files, with a size check for
  every load and a hash check for after a download.
- `SemanticCapability`: the architecture, OS and memory check that runs
  before a download and before every load.
- `SemanticLoadGuard`: a marker that turns semantic search off after a
  load that killed the process.
- `SemanticPageIndex`: one vector per page in a searchlight
  `VectorCollection`, one book at a time in 32-page batches that resume
  after a crash or cancel, with `pause` and `resume` after the current page.
  `SemanticPageIndex.spec` is the `VectorSpec` for this model and runtime.
- `IndexingPacer`: pauses indexing at thermal state fair (Android
  moderate), in Low Power Mode or battery saver, and on a low battery that
  is not charging; after heat it resumes only after 2 minutes at nominal.
- `IndexingQueue`: indexes the open book, then its Set, then recent books,
  with `bump` to move a group to the front.
- `EmbedWorker.start` turns ONNX Runtime's spin-waiting off by default;
  `spinning: true` turns it back on.
