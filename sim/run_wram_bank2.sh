#!/bin/sh
# #112 implementation-order step 3, WRAM half -- wram_sdram.v (unchanged) +
# rom_loader.v (unchanged), each through its OWN rtl/pce_sdram_bank2_client.v
# adapter instance, into rtl/pce_sdram_bank2.v's two independent client ports
# (no shared-port mux -- see sim/tb_wram_bank2.v header). Real HuC6280 bus
# cadence, same scripted stream sim/tb_wram.v already proved against the old
# engine.
#
#   sh sim/run_wram_bank2.sh
#
# Two runs:
#   FIX  (WREL_LEGACY=0, default) -- must print PASS.
#   CTRL (WREL_LEGACY=1)          -- restores the #103 pre-fix W_REL exit; must
#                                    print FAIL (reproduces the #104 non-boot,
#                                    on the new engine too).
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

SRC="sim/tb_wram_bank2.v \
     rtl/wram_sdram.v \
     rtl/rom_loader.v \
     rtl/flash_reader.v \
     rtl/pce_sdram_bank2_client.v \
     rtl/pce_sdram_bank2.v \
     sim/sdram_model.v \
     sim/flash_model.v"

echo "=== FIX  (WREL_LEGACY=0) -- expect PASS ==="
iverilog -g2012 -I rtl -Ptb_wram_bank2.WREL_LEGACY=0 -o sim/wram_bank2.vvp $SRC
vvp sim/wram_bank2.vvp | grep -E 'INFO|FAIL|RESULT|PASS|WARNING' || true

echo
echo "=== CTRL (WREL_LEGACY=1) -- expect FAIL (jam reproduced) ==="
iverilog -g2012 -I rtl -Ptb_wram_bank2.WREL_LEGACY=1 -o sim/wram_bank2_legacy.vvp $SRC
vvp sim/wram_bank2_legacy.vvp | grep -E 'INFO|FAIL|RESULT|PASS|WARNING' || true
