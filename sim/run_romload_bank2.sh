#!/bin/sh
# #112 implementation-order step 3 -- gate 2's own "ROM copy 0/262144" check.
# rom_loader.v (unchanged) -> rtl/pce_sdram_bank2_client.v (new adapter) ->
# rtl/pce_sdram_bank2.v (the #112 engine) -> sim/sdram_model.v, against a real
# flash_model.v holding sim/game.hex. See sim/tb_romload_bank2.v header.
#
#   sh sim/run_romload_bank2.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

SRC="sim/tb_romload_bank2.v \
     rtl/rom_loader.v \
     rtl/flash_reader.v \
     rtl/pce_sdram_bank2_client.v \
     rtl/pce_sdram_bank2.v \
     sim/sdram_model.v \
     sim/flash_model.v"

iverilog -g2012 -o sim/romload_bank2.vvp -I rtl $SRC
vvp sim/romload_bank2.vvp
