#!/bin/sh
# Puts the pinned model files in test/.cache/model for the embed tests:
# the int8 ONNX export (downloaded, SHA-256 checked) and the compact
# tokenizer file (written from the tokenizer.json that
# tool/parity/fetch_tokenizer.sh downloads).
set -eu
root="$(cd "$(dirname "$0")/../.." && pwd)"
dir="$root/test/.cache/model"
mkdir -p "$dir"
model="$dir/model_quantized.onnx"
if ! echo "f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193  $model" | shasum -a 256 -c - >/dev/null 2>&1; then
  curl -sSfL --retry 3 -o "$model" \
    https://huggingface.co/Xenova/multilingual-e5-small/resolve/761b726dd34fb83930e26aab4e9ac3899aa1fa78/onnx/model_quantized.onnx
  echo "f80102d3f2a1229f387d3c81909990d8945513e347b0eab049f7de3c6f98c193  $model" | shasum -a 256 -c -
fi
[ -f "$root/test/parity/.cache/tokenizer.json" ] || "$root/tool/parity/fetch_tokenizer.sh"
cd "$root"
dart run tool/tokenizer/compact.dart test/parity/.cache/tokenizer.json "$dir/tokenizer.e5tk"
