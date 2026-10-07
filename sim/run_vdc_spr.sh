#!/usr/bin/env bash
# #207 rung 3: VDC + VCE sprite bench with the dpram cross-port collision
# counter (sim/dpram_collide.vhd in place of rtl/dpram.vhd).
#   DOTCLOCK=0|1|2  FRAMES=N  SEED=N  sim/run_vdc_spr.sh
# Pass: no COLLIDE line, and WRITES lines present for SAT port a,
# SPR_LINE_BUF0/1 port a and the VCE palette port a.
set -euo pipefail
cd "$(dirname "$0")/.."
GHDL="${GHDL:-$HOME/AppData/Local/Microsoft/WinGet/Packages/ghdl.ghdl.ucrt64.mcode_Microsoft.Winget.Source_8wekyb3d8bbwe/bin/ghdl}"
WORK="${WORK:-sim/workvdcspr}"
mkdir -p "$WORK"
# Sim-only guard: the VDC's debug grid array SPR_TILE_FRAME(559..0) is indexed
# by SPR_LINE_X, which is 560..1023 for sprites hanging off the left/right
# edge. On silicon that write just misses; in GHDL it is a fatal bounds error.
# Guard it in a generated copy -- rtl/huc6270.vhd itself is not changed.
sed "s/SPR_TILE_FRAME(to_integer(SPR_LINE_X)) <= '1';/if SPR_LINE_X < 560 then SPR_TILE_FRAME(to_integer(SPR_LINE_X)) <= '1'; end if;/" \
  rtl/huc6270.vhd > "$WORK/huc6270_sim.vhd"
[ "$(diff --strip-trailing-cr rtl/huc6270.vhd "$WORK/huc6270_sim.vhd" | grep -c '^>')" = 1 ] || { echo "guard sed did not apply exactly once"; exit 1; }
"$GHDL" -a --std=08 -frelaxed -fsynopsys --workdir="$WORK" \
  rtl/init_pkg.vhd sim/dpram_collide.vhd "$WORK/huc6270_sim.vhd" rtl/huc6260.vhd sim/tb_vdc_spr.vhd
"$GHDL" -e --std=08 -frelaxed -fsynopsys --workdir="$WORK" tb_vdc_spr
"$GHDL" -r --std=08 -frelaxed -fsynopsys --workdir="$WORK" tb_vdc_spr \
  -gDOTCLOCK="${DOTCLOCK:-0}" -gFRAMES="${FRAMES:-6}" -gSEED="${SEED:-1}" \
  --ieee-asserts=disable --max-stack-alloc=0
