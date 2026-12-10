#!/bin/sh
# Downloads multilingual-e5-small's tokenizer.json at the pinned revision
# into test/parity/.cache for the tests.
set -eu
cache="$(dirname "$0")/../../test/parity/.cache"
mkdir -p "$cache"
curl -sSfL --retry 3 -o "$cache/tokenizer.json" \
  https://huggingface.co/intfloat/multilingual-e5-small/resolve/614241f622f53c4eeff9890bdc4f31cfecc418b3/tokenizer.json
echo "0b44a9d7b51c3c62626640cda0e2c2f70fdacdc25bbbd68038369d14ebdf4c39  $cache/tokenizer.json" |
  shasum -a 256 -c -
