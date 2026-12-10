"""Builds the bench assets from the pinned model and the sampled pages.

    uv run --no-project --python 3.12 --with onnxruntime==1.31.1 \
      --with tokenizers==0.22.1 --with numpy python tool/prepare.py \
      MODEL_DIR PAGES_JSONL QUESTIONS_JSON OUT_DIR

MODEL_DIR holds model_quantized.onnx and tokenizer.json. Writes pages.json
(the page texts), queries.json (the 40 question texts), tokens.json (the
passage ids Hugging Face gives each page, truncated to 512) and
reference.json (Python ONNX Runtime vectors of every page, with KleidiAI off
so an Apple silicon Mac with SME uses the int8 kernels phones use).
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
queries = [q[f] for q in questions for f in ('question', 'keywords')]
page_ids = [tok.encode('passage: ' + p).ids for p in pages]
json.dump(pages, open(f'{out}/pages.json', 'w'))
json.dump(queries, open(f'{out}/queries.json', 'w'))
json.dump(page_ids, open(f'{out}/tokens.json', 'w'))

opts = ort.SessionOptions()
opts.intra_op_num_threads = 2
opts.add_session_config_entry('mlas.disable_kleidiai', '1')
sess = ort.InferenceSession(f'{model_dir}/model_quantized.onnx', opts, providers=['CPUExecutionProvider'])
ref = []
for ids in page_ids:
    x = np.array([ids], dtype=np.int64)
    h = sess.run(['last_hidden_state'], {'input_ids': x, 'attention_mask': np.ones_like(x), 'token_type_ids': np.zeros_like(x)})[0][0]
    v = h.mean(0)
    ref.append((v / np.linalg.norm(v)).tolist())
json.dump({'onnxruntime': ort.__version__, 'kleidiai': False, 'vectors': ref}, open(f'{out}/reference.json', 'w'))
lens = [len(i) for i in page_ids]
print(f'{len(page_ids)} pages, tokens p50 {int(np.median(lens))}, {sum(l == 512 for l in lens)} at 512; {len(queries)} queries')
