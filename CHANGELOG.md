# Changelog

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
