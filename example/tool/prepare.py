"""Builds the bench assets from the pinned model and the sampled pages.

    uv run --no-project --python 3.12 --with onnxruntime==1.31.1 \
      --with tokenizers==0.22.1 --with numpy python tool/prepare.py \
      MODEL_DIR PAGES_JSONL QUESTIONS_JSON OUT_DIR

Writes tokens.json (passage and query ids, truncated to 512), texts.json
(the page texts with the passage prefix) and reference.json (Python ONNX
Runtime vectors of the first 50 pages, the cosine baseline).
"""
import json, sys
import numpy as np
import onnxruntime as ort
from tokenizers import Tokenizer

model_dir, pages_path, questions_path, out = sys.argv[1:5]
tok = Tokenizer.from_file(f'{model_dir}/tokenizer.json')
tok.enable_truncation(512)
pages = [json.loads(l)['text'] for l in open(pages_path)]
questions = json.load(open(questions_path))
texts = ['passage: ' + p for p in pages]
page_ids = [tok.encode(t).ids for t in texts]
query_ids = [tok.encode('query: ' + q[f]).ids for q in questions for f in ('question', 'keywords')]
json.dump({'pages': page_ids, 'queries': query_ids}, open(f'{out}/tokens.json', 'w'))
json.dump(texts, open(f'{out}/texts.json', 'w'))

opts = ort.SessionOptions()
opts.intra_op_num_threads = 2
sess = ort.InferenceSession(f'{model_dir}/model_quantized.onnx', opts, providers=['CPUExecutionProvider'])
ref = []
for ids in page_ids[:50]:
    x = np.array([ids], dtype=np.int64)
    h = sess.run(['last_hidden_state'], {'input_ids': x, 'attention_mask': np.ones_like(x), 'token_type_ids': np.zeros_like(x)})[0][0]
    v = h.mean(0)
    ref.append((v / np.linalg.norm(v)).tolist())
json.dump({'onnxruntime': ort.__version__, 'vectors': ref}, open(f'{out}/reference.json', 'w'))
lens = [len(i) for i in page_ids]
print(f'{len(page_ids)} pages, tokens p50 {int(np.median(lens))}, {sum(l == 512 for l in lens)} at 512; {len(query_ids)} queries')
