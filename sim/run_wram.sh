#!/bin/sh
# #103 -- the CPU work-RAM -> SDRAM client (rtl/wram_sdram.v) on the shared
# pce_sdram_ctrl CPU port, with rom_loader interleaved. Proves every byte the
# CPU writes to work RAM reads back and ROM fetches are unaffected.
#
#   sh sim/run_wram.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

SRC="sim/tb_wram.v \
     rtl/wram_sdram.v \
     rtl/pce_sdram_ctrl.v \
     rtl/sdram_ungated.sv \
     rtl/rom_loader.v \
     rtl/flash_reader.v \
     sim/sdram_model.v \
     sim/flash_model.v"

iverilog -g2012 -I rtl -o sim/wram.vvp $SRC
vvp sim/wram.vvp | grep -E 'INFO|FAIL|RESULT|PASS|WARNING' || true
