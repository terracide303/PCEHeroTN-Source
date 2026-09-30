#!/usr/bin/env bash
# prep-capture.sh -- run this BEFORE every hardware trial (flash / GAO capture /
# board read). It must print READY. A FAIL line means STOP: do not flash, do not
# hand Dennis a capture, fix the FAIL first.
#
# Why it exists: 2026-09-04 (#82). Dennis's Gowin analyzer opens
# PCEHeroTN.prog-instance/pcehero_nano_gao.gprj -- a git worktree that had
# silently drifted 29 commits behind. Two round-10 captures came back as
# reset-state all-zero windows before anyone noticed the analyzer was loading
# the round-9 .rao. This script makes that failure loud.
#
# 2026-09-05 (#82): drift is now a FAIL, not a WARN -- a WARN in a wall of `ok`
# lines is not loud. Also runs in single-checkout mode (no .prog-instance): #83
# retires the second worktree, and this guard must not start failing when it does.
#
# Usage:  tools/prep-capture.sh            (from the main checkout)
set -u
MAIN="$(cd "$(dirname "$0")/.." && pwd)"
PI="$(cd "$MAIN/../PCEHeroTN.prog-instance" 2>/dev/null && pwd || true)"
fail=0
say(){ printf '%s\n' "$*"; }

# #83 removed the second worktree, but a Windows lock can leave an empty
# `PCEHeroTN.prog-instance/` husk behind until the next reboot. An empty dir is
# not a checkout -- only treat PI as the analyzer checkout if it is a real git
# work tree, else fall through to single-checkout mode.
if [ -n "$PI" ] && ! git -C "$PI" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  say "note  ../PCEHeroTN.prog-instance exists but is not a git work tree (empty #83 husk) -- ignoring"
  PI=""
fi

# #166 (Dennis 2026-09-30): all dev work lives on the `dev` branch; main stays
# on RC1 until a dev build is tested OK. Trials run from dev. Override with
# PREP_BRANCH=main to check a release build.
BR="${PREP_BRANCH:-dev}"

git -C "$MAIN" fetch -q origin 2>/dev/null \
  || say "WARN  could not fetch origin -- the up-to-date checks run against a possibly stale origin/$BR"

# The checkout the analyzer actually reads its .gao/.rao from. With the second
# worktree still in place that is .prog-instance; once #83 lands it is the main
# checkout.
if [ -n "$PI" ]; then
  ANA="$PI"
  say "note  analyzer checkout = PCEHeroTN.prog-instance (second worktree; #83 retires it)"

  # #82: prog-instance/work has never held a commit of its own. If it is ahead of
  # or diverged from origin/main, `merge --ff-only` refuses, the worktree keeps
  # its stale .rao, and the capture loads the wrong config. That is the whole bug
  # -- FAIL, not WARN.
  AHEAD=$(git -C "$PI" rev-list --count origin/main..HEAD 2>/dev/null || echo "?")
  if [ "$AHEAD" = "0" ]; then
    git -C "$PI" merge --ff-only origin/main -q 2>/dev/null \
      && say "ok    prog-instance fast-forwarded to origin/main" \
      || { say "FAIL  prog-instance could not ff to origin/main (fetch failed, or refs locked -- check by hand)"; fail=1; }
  else
    say "FAIL  prog-instance is $AHEAD commit(s) ahead of / diverged from origin/main -- #82"
    say "      it must carry no commits of its own: land them on main, then 'git -C ../PCEHeroTN.prog-instance reset --hard origin/main'"
    fail=1
  fi

  MH=$(git -C "$MAIN" rev-parse HEAD)
  PH=$(git -C "$PI" rev-parse HEAD)
  if [ "$MH" = "$PH" ]; then
    say "ok    prog-instance HEAD == main HEAD  ($PH)"
  else
    say "FAIL  prog-instance HEAD $PH  !=  main HEAD $MH -- one of the two trees is stale"; fail=1
  fi
else
  ANA="$MAIN"
  say "note  analyzer checkout = main (single checkout, #83 done)"
fi

# The analyzer checkout must be on $BR and up to date with origin/$BR -- a stale
# checkout serves a stale .rao whether or not there is a second worktree.
CUR=$(git -C "$ANA" branch --show-current 2>/dev/null)
if [ "$CUR" = "$BR" ]; then
  say "ok    analyzer checkout is on $BR"
else
  say "FAIL  analyzer checkout is on '$CUR', expected '$BR' (#166) -- set PREP_BRANCH to override"; fail=1
fi
BEHIND=$(git -C "$ANA" rev-list --count HEAD..origin/$BR 2>/dev/null || echo "?")
if [ "$BEHIND" = "0" ]; then
  say "ok    analyzer checkout is up to date with origin/$BR"
else
  say "FAIL  analyzer checkout is $BEHIND commit(s) behind origin/$BR -- pull before capturing"; fail=1
fi

if cmp -s "$ANA/pcehero_nano.gao" "$ANA/pcehero_nano.rao"; then
  say "ok    .rao == .gao (analyzer will load the built config)"
else
  say "FAIL  pcehero_nano.rao != pcehero_nano.gao -- the analyzer will load a config that was never synthesised"; fail=1
fi

EXPR=$(grep -oE '<Expression>[^<]+' "$ANA/pcehero_nano.rao" | sed 's/<Expression>//')
NSIG=$(grep -c '<Signal capture_enable' "$ANA/pcehero_nano.rao")
say "note  analyzer trigger Expression = ${EXPR:-?}   captured signals = $NSIG"

FS="$MAIN/compiled/pcehero_nano_gao.fs"
if [ -f "$FS" ]; then
  say "note  bitstream to flash: compiled/pcehero_nano_gao.fs  blob $(git -C "$MAIN" hash-object "$FS")  (CheckSum $(grep -oE 'CheckSum: 0x[0-9A-Fa-f]+' "$FS" | head -1))"
fi

[ "$fail" = 0 ] && say "READY -- flash, then Dennis: open the .gprj, Run, power-cycle, export." \
                || say "NOT READY -- fix the FAIL lines above before handing Dennis a capture."
exit $fail
