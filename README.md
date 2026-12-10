# searchlight_semantic

Meaning-based search for [Searchlight](https://github.com/Jason-Holt-Digital/searchlight) with multilingual-e5-small. Work in progress; see the [semantic search plan](https://github.com/Jason-Holt-Digital/searchlight/blob/main/docs/plans/2026-12-09-semantic-search-plan.md).

## E5Tokenizer

`E5Tokenizer` turns text into the model's input ids, equal to what Hugging Face `tokenizers` gives for the model's `tokenizer.json`: added tokens matched first, SentencePiece's `Precompiled` normalizer, collapsed spaces, Metaspace words, unigram Viterbi, fused unknowns, `<s>`/`</s>`, and truncation to 512 ids.

```dart
final tokenizer = E5Tokenizer.read(File('tokenizer.e5tk').readAsBytesSync());
final ids = tokenizer.encode('query: how far can a character jump');
```

The text includes the `query: ` or `passage: ` prefix the model expects. `read` views the file in place; it takes about 3 ms on an M4 Mac mini.

Build the file from `tokenizer.json` (it refuses any other tokenizer pipeline):

```bash
tool/parity/fetch_tokenizer.sh   # pinned tokenizer.json into test/parity/.cache
dart run tool/tokenizer/compact.dart test/parity/.cache/tokenizer.json tokenizer.e5tk
```

## Loading the model safely

The model is two files in one directory, pinned by `E5Model`: the int8 ONNX export (118,308,185 bytes) and the compact tokenizer file (7,916,095 bytes). Check their hashes once after a download; a load checks only their sizes.

```dart
const model = E5Model('/path/to/model');
if (!await model.verifyHashes()) return deleteAndRetryDownload(); // once, after download

final capability = SemanticCapability.check(facts); // before download and before every load
if (!capability.isSupported) return showReason(capability.reason!);

final guard = SemanticLoadGuard(supportDirectory);
if (guard.state != LoadGuardState.clear) return; // a load died; ask before retrying
guard.begin();
try {
  final worker = await EmbedWorker.start(model);
  try {
    final vector = await worker.query('how far can a character jump');
    guard.succeeded();
  } finally {
    await worker.close();
  }
} on EmbedException catch (e) {
  // e.failure says why; text search keeps working.
}
```

- `SemanticCapability.check` takes `DeviceFacts` the app reads natively (architecture, OS version, total and available memory, Android's `lowMemory`) and returns a reason the reader can see.
- `SemanticLoadGuard` keeps a marker file from `begin` until the first successful embed. A marker found at start means the process died during a load; two in a row block further loads.
- `EmbedWorker` runs one ONNX Runtime session on its own isolate (CPU provider, 2 threads, memory arena on, memory pattern off). Each call embeds one text; a waiting query runs before any waiting passage. Every failure, including the isolate dying, completes the call with an `EmbedException`. `runtime` names the ONNX Runtime version and build commit, which vectors must share to be compared.

Tests for the worker need the model files and Python reference vectors:

```bash
tool/parity/fetch_tokenizer.sh
tool/embed/fetch_model.sh        # test/.cache/model
uv run --no-project --python 3.12 --with onnxruntime==1.31.1 --with numpy \
  python tool/embed/reference.py test/.cache/model/model_quantized.onnx test/.cache/reference.json
dart test
```

On an Apple silicon Mac with SME, compare Mac against Mac as above; to compare phone vectors, add `mlas.disable_kleidiai=1` to the reference command.

## Indexing books

`SemanticPageIndex` adds one vector per page to a searchlight `VectorCollection`, one group per book, in batches of 32 pages. Each batch is committed as soon as it is embedded, so a run that stops early resumes from the committed batches and loses at most the batch in progress. `pause` holds every run after the page it is embedding; `resume` continues. Cancelling the stream stops after the current page.

```dart
final worker = await EmbedWorker.start(model);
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
    print('${progress.pagesDone} of ${progress.pageCount}');
  }
}
vectors.finishRebuild(); // clears needsRebuild once every book is written again
```

A vector directory written with another model, tokenizer or ONNX Runtime build opens empty with `needsRebuild` true. Index every book again, then call `finishRebuild`; until a book is complete again, search it with text alone.

`tool/index_corpus.dart` indexes a folder of `pdftotext` books through `PdfPageIndex.disk` and checks the vector top 5 against expected page ids; see its doc comment.

## Parity

`test/parity/fixtures.json.gz` holds 14,651 texts with the ids `tokenizers` 0.22.1 gives them with each prefix: every page and paragraph of the public corpus, the Universal Declaration of Human Rights in 54 languages, the evaluation questions, edge cases, and a 7,265-token text. Sources and licenses: [`test/parity/ATTRIBUTION.md`](test/parity/ATTRIBUTION.md).

```bash
tool/parity/fetch_tokenizer.sh   # pinned tokenizer.json into test/parity/.cache
dart test

# Regenerate the fixtures; CORPUS_DIR and QUESTIONS_JSON are in searchlight's tool/searchbench
uv run --no-project --python 3.12 --with tokenizers==0.22.1 \
  python tool/parity/generate.py fixtures test/parity/.cache/tokenizer.json \
  CORPUS_DIR QUESTIONS_JSON test/parity/fixtures.json.gz

# Compare against other pages without committing them; prints counts and timings, never text.
# ids.jsonl holds the page text (owner-only file): delete it afterwards.
uv run --no-project --python 3.12 --with tokenizers==0.22.1 \
  python tool/parity/generate.py pages test/parity/.cache/tokenizer.json PAGES_JSONL ids.jsonl
dart run tool/parity/compare.dart tokenizer.e5tk ids.jsonl
rm ids.jsonl
```

## Layout

- `lib/`: the package.
- `tool/tokenizer/`, `tool/parity/`: the compact file writer and the parity tools; `tool/parity/results/` holds measured runs.
- `tool/embed/`: the model download and the Python reference vectors for the worker tests.
- `example/`: the device bench app (iOS, Android, macOS) and its tools. Not product code.
- `spike/sem-f/`: SEM-F results. `spike/sem-4/`: SEM-4 device results.
