#!/usr/bin/env bash
# prep-capture.sh -- run this BEFORE every GAO capture handoff to Dennis.
#
# Why it exists: 2026-09-04 (#82). Dennis's Gowin analyzer opens
# PCEHeroTN.prog-instance/pcehero_nano_gao.gprj -- a git worktree that had
# silently drifted 29 commits behind. Two round-10 captures came back as
# reset-state all-zero windows before anyone noticed the analyzer was loading
# the round-9 .rao. This script makes that failure loud.
#
# Usage:  tools/prep-capture.sh            (from the main checkout)
set -u
MAIN="$(cd "$(dirname "$0")/.." && pwd)"
PI="$(cd "$MAIN/../PCEHeroTN.prog-instance" 2>/dev/null && pwd || true)"
fail=0
say(){ printf '%s\n' "$*"; }

[ -n "$PI" ] || { say "FAIL  PCEHeroTN.prog-instance not found beside the main checkout"; exit 1; }

git -C "$PI" fetch -q origin 2>/dev/null
git -C "$PI" merge --ff-only origin/main -q 2>/dev/null \
  && say "ok    prog-instance fast-forwarded to origin/main" \
  || say "WARN  prog-instance could not ff to origin/main -- check it by hand"

MH=$(git -C "$MAIN" rev-parse HEAD)
PH=$(git -C "$PI" rev-parse HEAD)
if [ "$MH" = "$PH" ]; then
  say "ok    prog-instance HEAD == main HEAD  ($PH)"
else
  say "FAIL  prog-instance HEAD $PH  !=  main HEAD $MH"; fail=1
fi

if cmp -s "$PI/pcehero_nano.gao" "$PI/pcehero_nano.rao"; then
  say "ok    prog-instance .rao == .gao (analyzer will load the built config)"
else
  say "FAIL  prog-instance pcehero_nano.rao != pcehero_nano.gao"; fail=1
fi

EXPR=$(grep -oE '<Expression>[^<]+' "$PI/pcehero_nano.rao" | sed 's/<Expression>//')
NSIG=$(grep -c '<Signal capture_enable' "$PI/pcehero_nano.rao")
say "note  analyzer trigger Expression = ${EXPR:-?}   captured signals = $NSIG"

FS="$MAIN/compiled/pcehero_nano_gao.fs"
if [ -f "$FS" ]; then
  say "note  bitstream to flash: compiled/pcehero_nano_gao.fs  blob $(git -C "$MAIN" hash-object "$FS")  (CheckSum $(grep -oE 'CheckSum: 0x[0-9A-Fa-f]+' "$FS" | head -1))"
fi

[ "$fail" = 0 ] && say "READY -- flash, then Dennis: open the .gprj, Run, power-cycle, export." \
                || say "NOT READY -- fix the FAIL lines above before handing Dennis a capture."
exit $fail
