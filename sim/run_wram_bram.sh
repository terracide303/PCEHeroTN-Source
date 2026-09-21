#!/usr/bin/env bash
# #120 -- does rtl/wram_bram.vhd need a CPU-port stall at all?
#
# Real work.pce_top (rtl/pce_top_extram.vhd, USE_INTERNAL_RAM=0) + real HuC6280
# CPU + real rtl/wram_bram.vhd, wired with NO stall -- exactly
# rtl/pcehero_nano_top.v's WRAM_BRAM=1 wiring (dout -> EXT_RAM_DI directly,
# wram_rdy tied high). A real R-Type II boot runs against it; sim/pce_tb_wram.vhd's
# wram_check scoreboard checks every read against the last write to that
# work-RAM offset, at the exact cycle (EXT_RAM_CPU_CE) the real CPU latches
# CPU_DI.
#
#   sh sim/run_wram_bram.sh
#
# Expect: "PASS  wram_bram no-stall wiring coherent ..." with rd_bad=0 and
# rd_checked>0. Also watch "VRAM WR total" -- it should match pce_tb.vhd's
# #84 golden run (USE_INTERNAL_RAM=1) exactly; this ticket must not change
# what the game draws, only where work RAM lives.
#
# GHDL, mcode backend. See sim/README.md for the toolchain / winget install.
set -euo pipefail
cd "$(dirname "$0")/.."

GHDL="${GHDL:-$HOME/AppData/Local/Microsoft/WinGet/Packages/ghdl.ghdl.ucrt64.mcode_Microsoft.Winget.Source_8wekyb3d8bbwe/bin/ghdl}"
WORK=sim/work_wram_bram
mkdir -p "$WORK"

ROM_PATH="${ROM_PATH:-roms/game.pce}"
SIM_CYCLES="${SIM_CYCLES:-4000000}"

echo "== analyze =="
"$GHDL" -a --std=08 -frelaxed -fsynopsys --workdir="$WORK" \
  rtl/init_pkg.vhd \
  rtl/dpram.vhd rtl/dprom.vhd \
  rtl/huc6270.vhd rtl/psg.vhd rtl/cd_stub_mist.vhd \
  rtl/huc6260.vhd source/mist/huc6202.vhd \
  source/mister/CEGen.vhd \
  source/mister/HUC6280/HUC6280_PKG.vhd \
  source/mister/HUC6280/AddSubBCD.vhd \
  source/mister/HUC6280/HUC6280_AG.vhd \
  source/mister/HUC6280/HUC6280_ALU.vhd \
  source/mister/HUC6280/HUC6280_MC.vhd \
  source/mister/HUC6280/HUC6280_CPU.vhd \
  source/mister/HUC6280/HUC6280.vhd \
  rtl/pce_top_extram.vhd \
  rtl/wram_bram.vhd \
  sim/pce_tb_wram.vhd

echo "== elaborate =="
"$GHDL" -e --std=08 -frelaxed -fsynopsys --workdir="$WORK" pce_tb_wram

echo "== run  ROM_PATH=$ROM_PATH SIM_CYCLES=$SIM_CYCLES =="
"$GHDL" -r --std=08 -frelaxed -fsynopsys --workdir="$WORK" pce_tb_wram \
  -gROM_PATH="$ROM_PATH" \
  -gSIM_CYCLES="$SIM_CYCLES" \
  --ieee-asserts=disable --max-stack-alloc=0 \
  | tee sim/run_wram_bram.log \
  | grep -E 'RESULT|PASS|FAIL|ROM content check|RESET released|VRAM WR total'
