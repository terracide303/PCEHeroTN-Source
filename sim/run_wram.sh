#!/bin/sh
# #103 -- the CPU work-RAM -> SDRAM client (rtl/wram_sdram.v) on the shared
# pce_sdram_ctrl CPU port, with rom_loader interleaved, driven at real HuC6280
# bus cadence (ext_* held across back-to-back cycles, advance on a modelled
# CPU_CE). Proves every byte the CPU writes to work RAM reads back, ROM fetches
# are unaffected, and wram_sdram never jams in W_REL.
#
#   sh sim/run_wram.sh
#
# Two runs:
#   FIX  (WREL_LEGACY=0, default) -- must print PASS.
#   CTRL (WREL_LEGACY=1)          -- restores the #103 pre-fix W_REL exit; must
#                                    print FAIL (reproduces the #104 non-boot).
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

echo "=== FIX  (WREL_LEGACY=0) -- expect PASS ==="
iverilog -g2012 -I rtl -Ptb_wram.WREL_LEGACY=0 -o sim/wram.vvp $SRC
vvp sim/wram.vvp | grep -E 'INFO|FAIL|RESULT|PASS|WARNING' || true

echo
echo "=== CTRL (WREL_LEGACY=1) -- expect FAIL (jam reproduced) ==="
iverilog -g2012 -I rtl -Ptb_wram.WREL_LEGACY=1 -o sim/wram_legacy.vvp $SRC
vvp sim/wram_legacy.vvp | grep -E 'INFO|FAIL|RESULT|PASS|WARNING' || true
