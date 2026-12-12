#!/bin/sh
# Puts the pinned model files in test/.cache/model for the embed tests: the
# int8 ONNX export (downloaded to test/.cache/source, SHA-256 checked) split
# by tool/model/split.py, the compact tokenizer file (written from the
# tokenizer.json that tool/parity/fetch_tokenizer.sh downloads) and the
# license. Fails unless every file matches E5Model's hashes. PYTHON names a
# Python with onnx 1.23.2; the default runs it through uv.
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$root"
source=test/.cache/source/model_quantized.onnx
dir=test/.cache/model
mkdir -p "$(dirname "$source")" "$dir"
if ! echo "f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193  $source" | shasum -a 256 -c - >/dev/null 2>&1; then
  curl -sSfL --retry 3 -o "$source" \
    https://huggingface.co/Xenova/multilingual-e5-small/resolve/761b726dd34fb83930e26aab4e9ac3899aa1fa78/onnx/model_quantized.onnx
  echo "f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193  $source" | shasum -a 256 -c -
fi
${PYTHON:-uv run --no-project --python 3.12 --with onnx==1.23.2 python} tool/model/split.py "$source" "$dir"
[ -f test/parity/.cache/tokenizer.json ] || tool/parity/fetch_tokenizer.sh
dart run tool/tokenizer/compact.dart test/parity/.cache/tokenizer.json "$dir/tokenizer.e5tk"
cp tool/model/e5-small.LICENSE "$dir/LICENSE"
shasum -a 256 -c - <<SUMS
3c4191517ee97b6721d6b2a6847452dfa90bb08d028793fc400fd84b9975c222  $dir/model.onnx
99a98b9ad7c53cfb265878082e13c12c754a39c250c92f725e8c92027eaef8e4  $dir/model.onnx.data
f506f58211e106df29344ebb12ac760c962e03cacb60bd8a44d51b90b3952600  $dir/tokenizer.e5tk
904dc4d8749877f1dba1cda48200d2462dccbeb7c134d5e4ef6fa75e0198c8fe  $dir/LICENSE
SUMS
