#!/bin/sh
# #112 -- adversarial starvation check, sim/tb_bank2_starve.v's own header.
set -e
export PATH="/c/iverilog/bin:$PATH"
iverilog -g2012 -o sim/bank2_starve.vvp -I rtl \
    sim/tb_bank2_starve.v rtl/pce_sdram_bank2.v sim/sdram_model.v
vvp sim/bank2_starve.vvp
