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
- `example/`: the SEM-F bench app (iOS, Android, macOS) and its tools. Not product code.
- `spike/sem-f/`: SEM-F results.
