#!/bin/sh
# #112 -- reproduce the sdtest2 hardware access shape (docs/captures/r20_plan.md
# "The capture -- CONFIRMED") in simulation.
set -e
export PATH="/c/iverilog/bin:$PATH"
iverilog -g2012 -o sim/bank2_stream.vvp -I rtl \
    sim/tb_bank2_stream.v rtl/pce_sdram_bank2.v sim/sdram_model.v
vvp sim/bank2_stream.vvp
