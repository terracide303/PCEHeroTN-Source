#!/usr/bin/env bash
# #81 -- @sim: the $0138=$CC + forced-live-timer + FLAG_I-cleared run.
# Analyse, elaborate, then run both the patched ROM and the clean-ROM control
# through pce_tb with TIQ_INJECT=1 (forces TMR_EN, clears FLAG_I once after the
# MPR setup). See docs/SIM_NOTES.md for the result row.
set -e
cd "$(dirname "$0")/.."

GHDL_BIN="$HOME/AppData/Local/Microsoft/WinGet/Packages/ghdl.ghdl.ucrt64.mcode_Microsoft.Winget.Source_8wekyb3d8bbwe/bin"
export PATH="$PATH:$GHDL_BIN"

FLAGS="--std=08 -frelaxed -fsynopsys --workdir=sim/work"
CYCLES="${CYCLES:-700000}"

echo "=== analyse ==="
ghdl -a $FLAGS \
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
  sim/pce_tb.vhd

echo "=== elaborate ==="
ghdl -e $FLAGS pce_tb

echo "=== run: patched ROM ($0138=CC) + TIQ inject ==="
ghdl -r $FLAGS pce_tb \
  -gROM_PATH=sim/game_r9patch.pce -gTIQ_INJECT=1 -gSIM_CYCLES=$CYCLES \
  --ieee-asserts=disable > sim/r9tiq_patched.log 2>&1 || true

echo "=== run: clean ROM control + TIQ inject ==="
ghdl -r $FLAGS pce_tb \
  -gROM_PATH=roms/game.pce -gTIQ_INJECT=1 -gSIM_CYCLES=$CYCLES \
  --ieee-asserts=disable > sim/r9tiq_control.log 2>&1 || true

echo "=== done. logs: sim/r9tiq_patched.log  sim/r9tiq_control.log ==="
