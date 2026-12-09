#!/bin/sh
# Out-of-memory sweep: one oom run per level, each followed by a status run
# so a kill still leaves the marker and progress log.
# tool/oom_sweep_android.sh SERIAL OUT_DIR LEVEL...
set -u
serial=$1
out=$2
shift 2
for level in "$@"; do
  adb -s "$serial" shell 'dumpsys battery | grep -E "level|temperature"' | tr -s ' \n' ' '
  echo
  tool/run_android.sh "$serial" "$out" oom "$level"
  tool/run_android.sh "$serial" "$out" status
done
