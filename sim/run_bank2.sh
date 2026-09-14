#!/bin/sh
# #112 -- bank_interleave_spec.md implementation order, step 1.
set -e
export PATH="/c/iverilog/bin:$PATH"
iverilog -g2012 -o sim/bank2.vvp -I rtl \
    sim/tb_bank2.v rtl/pce_sdram_bank2.v sim/sdram_model.v
vvp sim/bank2.vvp
