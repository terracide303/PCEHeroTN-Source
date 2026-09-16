#!/bin/sh
# #112 -- proves rtl/pce_reset_seq.v releases reset_n under both the old
# (pce_sdram_ctrl-style failsafe tick) and new (SDRAM_BANK2, plain
# free-running tick) sources, and that a round-5-style circular dependency
# still fails to release -- see sim/tb_reset_seq.v header.
#
#   sh sim/run_reset_seq.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -I rtl -o sim/reset_seq.vvp \
    sim/tb_reset_seq.v rtl/pce_reset_seq.v
vvp sim/reset_seq.vvp
