#!/bin/sh
# #30 -- CLOSES(sim), rung 1: source/fpga_companion/sdc.v decodes
# SPI_SDC_INSERTED/DIRECT correctly -- see sim/tb_sdc.v header.
#
#   sh sim/run_sdc.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/sdc.vvp \
    sim/tb_sdc.v source/fpga_companion/sdc.v
vvp sim/sdc.vvp
