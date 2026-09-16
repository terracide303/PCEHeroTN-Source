#!/bin/sh
# #112 -- WRAM-idle refresh starvation check, sim/tb_bank2_wram_idle_refresh.v's own header.
set -e
export PATH="/c/iverilog/bin:$PATH"
iverilog -g2012 -o sim/bank2_wram_idle_refresh.vvp -I rtl \
    sim/tb_bank2_wram_idle_refresh.v rtl/pce_sdram_bank2.v sim/sdram_model.v
vvp sim/bank2_wram_idle_refresh.vvp
