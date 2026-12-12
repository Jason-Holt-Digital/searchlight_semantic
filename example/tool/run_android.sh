#!/bin/sh
# Runs one bench mode on an Android device or emulator and pulls the results.
# The app reads and writes its internal files directory, which adb reaches
# with run-as because the release build is debuggable. Push the assets in
# BENCH (default /tmp/sem4/bench) once with `tool/run_android.sh SERIAL push`.
# tool/run_android.sh SERIAL OUT_DIR MODE [PARAMS...]
# With KILL_AFTER=N, sends SIGKILL to the app N seconds after launch (needs a
# rooted emulator). MAX_WAIT (seconds, default 1200) bounds the wait for a
# result.
set -eu
serial=$1
app=com.jasonholtdigital.semfbenchtest
as() { adb -s "$serial" shell run-as $app "$@"; }
if [ "$2" = push ]; then
  tmp=/data/local/tmp/semf
  adb -s "$serial" shell mkdir -p $tmp
  as mkdir -p files/bench
  for f in model.onnx model.onnx.data LICENSE tokenizer.e5tk tokenizer.json pages.json queries.json tokens.json reference.json srd-5.1.pdf; do
    [ -f "${BENCH:-/tmp/sem4/bench}/$f" ] || continue
    adb -s "$serial" push "${BENCH:-/tmp/sem4/bench}/$f" $tmp/ >/dev/null
    as cp $tmp/$f files/bench/
  done
  if [ -d "${BENCH:-/tmp/sem4/bench}/pages" ]; then
    tar -cf - -C "${BENCH:-/tmp/sem4/bench}" pages | adb -s "$serial" shell "cat > $tmp/pages.tar"
    as tar -xf $tmp/pages.tar -C files/bench
  fi
  adb -s "$serial" shell rm -r $tmp
  exit 0
fi
out=$2
shift 2
count() { as ls files/results 2>/dev/null | grep -c '\.json' || true; }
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
while [ "$(count)" -le "$before" ] && [ $i -lt $((${MAX_WAIT:-1200} / 5)) ]; do
  sleep 5
  i=$((i + 1))
  if ! adb -s "$serial" shell pidof $app >/dev/null; then
    echo "$*: process gone after $((i * 5)) s"
    break
  fi
done
mkdir -p "$out/results"
adb -s "$serial" exec-out run-as $app tar -cf - -C files results | tar -xf - -C "$out"
echo "$*: $(find "$out" -name '*.json' | wc -l | tr -d ' ') result files in $out"
