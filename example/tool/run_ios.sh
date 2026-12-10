#!/bin/sh
# Runs one bench mode on an iPhone and copies the results back. Copy the
# assets in BENCH (default /tmp/sem4/bench) once with
# `tool/run_ios.sh DEVICE_UDID push`.
# tool/run_ios.sh DEVICE_UDID OUT_DIR MODE [PARAMS...]
# With KILL_AFTER=N, sends SIGKILL to the app N seconds after launch.
# MAX_WAIT (seconds, default 600) bounds the wait for a result.
set -eu
udid=$1
app=com.jasonholtdigital.semfbenchtest
if [ "$2" = push ]; then
  xcrun devicectl device copy to --device "$udid" --domain-type appDataContainer \
    --domain-identifier $app --source "${BENCH:-/tmp/sem4/bench}" --destination Documents/bench >/dev/null
  exit 0
fi
out=$2
shift 2
json=$(mktemp)
xcrun devicectl device info apps --device "$udid" --bundle-id $app --json-output "$json" >/dev/null
path=$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['result']['apps'][0]['url'][7:])" "$json")
pid() {
  xcrun devicectl device info processes --device "$udid" 2>/dev/null | awk -v p="${path}Runner" '$2 == p {print $1}'
}
count() {
  xcrun devicectl device info files --device "$udid" --domain-type appDataContainer \
    --domain-identifier $app --subdirectory Documents/results 2>/dev/null | grep -c '\.json' || true
}
before=$(count)
xcrun devicectl device process launch --device "$udid" --terminate-existing $app "$@" >/dev/null
if [ -n "${KILL_AFTER:-}" ]; then
  sleep "$KILL_AFTER"
  xcrun devicectl device process signal --device "$udid" --pid "$(pid)" --signal SIGKILL >/dev/null
  echo "$*: sent SIGKILL after $KILL_AFTER s"
  exit 0
fi
i=0
while [ "$(count)" -le "$before" ] && [ $i -lt $((${MAX_WAIT:-600} / 5)) ]; do
  sleep 5
  i=$((i + 1))
  if [ -z "$(pid)" ]; then
    echo "$*: process gone after about $((i * 5)) s"
    break
  fi
done
mkdir -p "$out"
xcrun devicectl device copy from --device "$udid" --domain-type appDataContainer \
  --domain-identifier $app --source Documents/results --destination "$out" >/dev/null 2>&1 || true
echo "$*: $(find "$out" -name '*.json' | wc -l | tr -d ' ') result files in $out"
