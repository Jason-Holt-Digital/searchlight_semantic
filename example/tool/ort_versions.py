"""Embeds the first 50 bench pages with one Python ONNX Runtime version and
compares the vectors with a device result and with other versions.

    uv run --no-project --python 3.12 --with onnxruntime==VERSION --with numpy \
      python tool/ort_versions.py MODEL TOKENS_JSON OUT_DIR [CONFIG_KEY=VALUE]

Writes OUT_DIR/VERSION.npy, or VERSION+CONFIG_KEY=VALUE.npy with a session config
entry such as mlas.disable_kleidiai=1. Compare with tool/ort_compare.py.
"""
import json, os, platform, sys
import numpy as np
import onnxruntime as ort

model, tokens, out = sys.argv[1:4]
opts = ort.SessionOptions()
opts.intra_op_num_threads = 2
name = ort.__version__
if len(sys.argv) > 4:
    key, value = sys.argv[4].split('=', 1)
    opts.add_session_config_entry(key, value)
    name += f'+{key}={value}'
sess = ort.InferenceSession(model, opts, providers=['CPUExecutionProvider'])
vs = []
for ids in json.load(open(tokens))['pages'][:50]:
    x = np.array([ids], dtype=np.int64)
    h = sess.run(['last_hidden_state'], {'input_ids': x, 'attention_mask': np.ones_like(x), 'token_type_ids': np.zeros_like(x)})[0][0]
    v = h.mean(0)
    vs.append(v / np.linalg.norm(v))
os.makedirs(out, exist_ok=True)
np.save(f'{out}/{name}.npy', np.array(vs))
print(name, platform.machine(), platform.platform())
