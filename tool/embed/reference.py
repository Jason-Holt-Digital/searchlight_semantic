"""Writes Python ONNX Runtime reference vectors for 500 public parity texts.

    uv run --no-project --python 3.12 --with onnxruntime==1.31.1 \
      --with numpy python tool/embed/reference.py MODEL_ONNX OUT_JSON [mlas.disable_kleidiai=1]

The texts come from test/parity/fixtures.json.gz, whose ids equal Hugging
Face `tokenizers` (truncated to 512): 236 English pages (every long one
first, so truncation is covered), the German and Spanish Universal
Declaration paragraphs and evaluation questions, and the English questions
as queries. Session config entries after OUT_JSON are passed to ONNX
Runtime; on an Apple silicon Mac with SME, `mlas.disable_kleidiai=1`
matches the int8 kernels phones use.
"""
import gzip, json, sys
import numpy as np
import onnxruntime as ort

model, out, *config = sys.argv[1:]
cases = json.load(gzip.open('test/parity/fixtures.json.gz'))['cases']
by_source = {c['source']: c for c in cases}


def pick(prefix, sources):
    return [(prefix, s) for s in sources]


pages = [c for c in cases if c['source'].startswith(('srd-5.1', 'fate-core-srd'))]
pages.sort(key=lambda c: -len(c['passage']))
long_pages = [c['source'] for c in pages if len(c['passage']) == 512]
rest = [c['source'] for c in pages if len(c['passage']) < 512]
english = (long_pages[:60] + rest[:: max(1, len(rest) // 176)])[:236]
german = [s for s in by_source if s.startswith('udhr deu_1996 ')]
spanish = [s for s in by_source if s.startswith('udhr spa ')]
questions = [s for s in by_source if s.startswith('question ')]
selected = (
    pick('passage', english)
    + pick('passage', german + spanish)
    + pick('query', [s for s in questions if s.endswith((' de', ' es', ' question', ' keywords'))])
)
assert len(selected) == 500, len(selected)

opts = ort.SessionOptions()
opts.intra_op_num_threads = 2
opts.enable_mem_pattern = False
for entry in config:
    key, value = entry.split('=', 1)
    opts.add_session_config_entry(key, value)
sess = ort.InferenceSession(model, opts, providers=['CPUExecutionProvider'])
rows = []
for prefix, source in selected:
    ids = by_source[source][prefix]
    x = np.array([ids], dtype=np.int64)
    h = sess.run(['last_hidden_state'], {
        'input_ids': x,
        'attention_mask': np.ones_like(x),
        'token_type_ids': np.zeros_like(x),
    })[0][0]
    v = h.mean(0)
    rows.append({'source': source, 'prefix': prefix, 'tokens': len(ids),
                 'vector': (v / np.linalg.norm(v)).round(7).tolist()})
json.dump({'onnxruntime': ort.__version__, 'config': config, 'cases': rows}, open(out, 'w'))
print(f'{len(rows)} vectors, {sum(r["tokens"] == 512 for r in rows)} truncated to 512, ORT {ort.__version__} {config}')
