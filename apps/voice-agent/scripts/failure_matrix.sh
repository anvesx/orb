#!/usr/bin/env bash
# Breaks a call on purpose in each way the worker can fail, and checks the app is told and the call ends
# (docs/design/failures.md). Needs the stack started with ORB_FAULTS=1, e.g.
#   ORB_FAULTS=1 scripts/dev.sh --gemini --no-tunnel
#   apps/voice-agent/scripts/failure_matrix.sh
set -uo pipefail
cd "$(dirname "$0")/.."
PY=${ORB_PYTHON:-python}
pass=0 fail=0
row() {  # mode fault expected-code
  if out=$("$PY" scripts/join_check.py --mode "$1" --fault "$2" --expect-failure "$3" 2>&1); then
    pass=$((pass + 1)); printf 'ok    %-12s %-13s %s\n' "$1" "$2" "$(tail -2 <<<"$out" | head -1)"
  else
    fail=$((fail + 1)); printf 'FAIL  %-12s %-13s %s\n' "$1" "$2" "$(tail -1 <<<"$out")"
  fi
}
row gemini-live service_down service_down
row gemini-live no_key key_missing
row gemini-live model_error model_lost
row cascade brain_fail brain_failed
echo "$pass passed, $fail failed"
[[ $fail == 0 ]]
