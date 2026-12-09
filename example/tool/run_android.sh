#!/bin/sh
# Runs one bench mode on a rooted Android emulator and pulls the results.
# The app reads and writes its internal files directory, which only root
# can reach from adb. Push the assets once with `tool/run_android.sh SERIAL
# push`.
# tool/run_android.sh SERIAL OUT_DIR MODE [PARAMS...]
# With KILL_AFTER=N, sends SIGKILL to the app N seconds after launch.
set -eu
serial=$1
app=com.jasonholtdigital.semfbenchtest
dir=/data/data/$app/files
adb -s "$serial" root >/dev/null
adb -s "$serial" wait-for-device
if [ "$2" = push ]; then
  adb -s "$serial" shell mkdir -p $dir/bench
  for f in model_quantized.onnx tokenizer.bin tokenizer.json tokens.json texts.json srd-5.1.pdf; do
    adb -s "$serial" push "/tmp/semf/bench/$f" $dir/bench/ >/dev/null
  done
  owner=$(adb -s "$serial" shell stat -c %u:%g /data/data/$app)
  adb -s "$serial" shell chown -R "$owner" $dir
  exit 0
fi
out=$2
shift 2
count() { adb -s "$serial" shell "ls $dir/results 2>/dev/null" | grep -c '\.json' || true; }
before=$(count)
adb -s "$serial" shell am force-stop $app
adb -s "$serial" shell am start -n $app/com.jasonholtdigital.semf_bench.MainActivity --es semf "'$*'" >/dev/null
if [ -n "${KILL_AFTER:-}" ]; then
  sleep "$KILL_AFTER"
  adb -s "$serial" shell kill -9 "$(adb -s "$serial" shell pidof $app)"
  echo "$*: sent SIGKILL after $KILL_AFTER s"
  exit 0
fi
i=0
while [ "$(count)" -le "$before" ] && [ $i -lt 240 ]; do
  sleep 5
  i=$((i + 1))
  if ! adb -s "$serial" shell pidof $app >/dev/null; then
    echo "$*: process gone after $((i * 5)) s"
    break
  fi
done
mkdir -p "$out"
adb -s "$serial" pull $dir/results "$out" >/dev/null 2>&1 || true
echo "$*: $(find "$out" -name '*.json' | wc -l | tr -d ' ') result files in $out"
