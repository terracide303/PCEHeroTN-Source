#!/usr/bin/env bash
# #91 sweep: REF control + SDRAM return-path model across latency / sync-window.
# Writes a one-line-per-config summary to sim/m91_results.txt.
set -uo pipefail
cd "$(dirname "$0")/.."
CY="${SIM_CYCLES:-700000}"
OUT=sim/m91_results.txt
: > "$OUT"

run() {
  local model="$1" lat="$2" sync="$3"
  local log
  log="$(RETURN_MODEL="$model" RET_LAT="$lat" SYNC_MOD="$sync" SIM_CYCLES="$CY" bash sim/run91.sh 2>&1)"
  local res phase first
  res="$(echo "$log" | grep -oE 'M91 RESULT .*mismatches=[0-9]+' | tail -1)"
  first="$(echo "$log" | grep -oE 'M91 FIRST  .*got=\$[0-9A-Fa-f]+' | tail -1)"
  echo "$res   | $first" | tee -a "$OUT"
  echo "$log" | grep -oE 'M91 PHASE  dot=[0-7]  checks=[0-9]+  mismatch=[0-9]+' | sed 's/^/    /' >> "$OUT"
}

echo "== #91 sweep, SIM_CYCLES=$CY, $(date) ==" | tee -a "$OUT"
run ref   1 0
run sdram 1 0
run sdram 4 0
run sdram 6 0
run sdram 9 0
run sdram 12 0
run sdram 9 6
run sdram 6 6
echo "== done $(date) ==" | tee -a "$OUT"
