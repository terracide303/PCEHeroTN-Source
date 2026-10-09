#!/usr/bin/env bash
# #91 rung-3 read-path bench driver.
# Builds pce_tb91 (a copy of pce_tb.vhd with the VRAM stub replaced by the
# read-return-path model + zero-latency shadow checker) and runs it.
#
#   RETURN_MODEL = ref    -> reference: comb addr in, data registered 1 CLK  (the dpram contract)
#   RETURN_MODEL = sdram  -> shipped:   addr registered 1 CLK, N-CLK windowed access, comb return
#   RET_LAT      = N       -> sdram model: extra CLK cycles of access latency after the input reg
#   SYNC_MOD     = M       -> sdram model: access starts only on CLK where (cycle mod M)==0 (0=off)
#
# Usage: RETURN_MODEL=sdram RET_LAT=9 SYNC_MOD=6 SIM_CYCLES=5000000 sim/run91.sh
set -euo pipefail
cd "$(dirname "$0")/.."

GHDL="${GHDL:-$HOME/AppData/Local/Microsoft/WinGet/Packages/ghdl.ghdl.ucrt64.mcode_Microsoft.Winget.Source_8wekyb3d8bbwe/bin/ghdl}"
WORK=sim/work91c
mkdir -p "$WORK"

RETURN_MODEL="${RETURN_MODEL:-ref}"
RET_LAT="${RET_LAT:-9}"
SYNC_MOD="${SYNC_MOD:-0}"
SIM_CYCLES="${SIM_CYCLES:-5000000}"
ROM_PATH="${ROM_PATH:-roms/game.pce}"
VRAM_INIT="${VRAM_INIT:-pattern}"
QUIET="${QUIET:-0}"
PROG_EVERY="${PROG_EVERY:-500000}"
SNAP_EVERY="${SNAP_EVERY:-0}"

echo "== analyze =="
"$GHDL" -a --std=08 -frelaxed -fsynopsys --workdir="$WORK" \
  rtl/init_pkg.vhd \
  sim/dpram_collide.vhd rtl/dprom.vhd \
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
  sim/pce_tb91.vhd

echo "== elaborate =="
"$GHDL" -e --std=08 -frelaxed -fsynopsys --workdir="$WORK" pce_tb91

echo "== run  RETURN_MODEL=$RETURN_MODEL RET_LAT=$RET_LAT SYNC_MOD=$SYNC_MOD SIM_CYCLES=$SIM_CYCLES =="
"$GHDL" -r --std=08 -frelaxed -fsynopsys --workdir="$WORK" pce_tb91 \
  -gROM_PATH="$ROM_PATH" \
  -gVRAM_INIT="$VRAM_INIT" \
  -gRETURN_MODEL="$RETURN_MODEL" \
  -gRET_LAT="$RET_LAT" \
  -gSYNC_MOD="$SYNC_MOD" \
  -gTRACE_LO="${TRACE_LO:-0}" \
  -gTRACE_HI="${TRACE_HI:-0}" \
  -gQUIET="$QUIET" \
  -gPROG_EVERY="$PROG_EVERY" \
  -gSNAP_EVERY="$SNAP_EVERY" \
  -gSIM_CYCLES="$SIM_CYCLES" \
  --ieee-asserts=disable --max-stack-alloc=0
