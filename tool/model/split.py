"""Splits the pinned int8 ONNX export into a graph and a weights file.

    uv run --no-project --python 3.12.16 --with onnx==1.23.2 \
      python tool/model/split.py MODEL_QUANTIZED_ONNX OUT_DIR

Writes OUT_DIR/model.onnx (the graph) and OUT_DIR/model.onnx.data (every
initializer of 1,024 bytes or more, each starting on a 64 KiB boundary).
ONNX Runtime memory-maps aligned external data on the CPU, so the weights
stay pages backed by the file instead of a copy on the heap. The vectors
are the same as the single file's. Checks the input's SHA-256 first.
"""
import hashlib, sys
from pathlib import Path

import onnx
from onnx import external_data_helper

SOURCE_SHA256 = 'f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193'
DATA = 'model.onnx.data'
ALIGN = 1 << 16

source, out = Path(sys.argv[1]), Path(sys.argv[2])
if hashlib.sha256(source.read_bytes()).hexdigest() != SOURCE_SHA256:
    sys.exit(f'{source} is not the pinned export')
out.mkdir(parents=True, exist_ok=True)
model = onnx.load(source)
with open(out / DATA, 'wb') as data:
    for tensor in model.graph.initializer:
        if len(tensor.raw_data) < 1024:
            continue
        offset = data.tell()
        offset += -offset % ALIGN
        data.write(b'\0' * (offset - data.tell()))
        data.write(tensor.raw_data)
        external_data_helper.set_external_data(
            tensor, DATA, offset=offset, length=len(tensor.raw_data))
        tensor.ClearField('raw_data')
        tensor.data_location = onnx.TensorProto.EXTERNAL
onnx.save_model(model, out / 'model.onnx')
for name in ['model.onnx', DATA]:
    path = out / name
    print(name, path.stat().st_size, hashlib.sha256(path.read_bytes()).hexdigest())
