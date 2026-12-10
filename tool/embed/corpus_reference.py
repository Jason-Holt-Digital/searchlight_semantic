"""Python ONNX Runtime reference vectors for a whole corpus, one page per call.

    uv run --no-project --python 3.12 --with onnxruntime==1.31.1 \
      --with tokenizers==0.22.1 --with numpy python tool/embed/corpus_reference.py \
      MODEL_ONNX TOKENIZER_JSON CHECK_DIR

CHECK_DIR holds `pages.jsonl` (`{"id": "<book>:<page>", "text": ...}` per
page, as `tool/index_corpus.dart` writes it) and `questions.json`. Writes
`pages.f32` and `ids.txt` (one float32 row and id per page) and
`queries.f32` (each question's `question` and `keywords` forms, in that
order) for `tool/index_corpus.dart` to check against. Each text is run
alone, as `EmbedWorker` runs it: a padded batch gives slightly different
vectors (minimum cosine about 0.999 on the SL-5 corpus).
"""
import json, sys
import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

model, tokenizer, check = sys.argv[1:]
tok = Tokenizer.from_file(tokenizer)
tok.enable_truncation(512)
opts = ort.SessionOptions()
opts.intra_op_num_threads = 2
opts.enable_mem_pattern = False
sess = ort.InferenceSession(model, opts, providers=['CPUExecutionProvider'])


def embed(text):
    x = np.array([tok.encode(text).ids], dtype=np.int64)
    h = sess.run(['last_hidden_state'], {
        'input_ids': x,
        'attention_mask': np.ones_like(x),
        'token_type_ids': np.zeros_like(x),
    })[0][0]
    v = h.mean(0)
    return (v / np.linalg.norm(v)).astype(np.float32)


with open(f'{check}/pages.f32', 'wb') as f, open(f'{check}/ids.txt', 'w') as ids:
    for line in open(f'{check}/pages.jsonl'):
        page = json.loads(line)
        f.write(embed('passage: ' + page['text']).tobytes())
        ids.write(page['id'] + '\n')
with open(f'{check}/queries.f32', 'wb') as f:
    for q in json.load(open(f'{check}/questions.json')):
        for form in ('question', 'keywords'):
            f.write(embed('query: ' + q[form]).tobytes())
print('ORT', ort.__version__)
