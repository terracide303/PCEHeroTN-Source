#!/bin/sh
# #31 round 19 -- CLOSES(sim, gate for the next hardware trial): the real
# bit-level SPI ground truth for sdc_mcu_read.v's CMD_STATUS/CORE_RW byte
# offsets -- see sim/tb_sdc_spi_ground_truth.v header.
#
#   sh sim/run_sdc_spi_ground_truth.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/sdc_spi_ground_truth.vvp \
    sim/tb_sdc_spi_ground_truth.v \
    source/fpga_companion/mcu_spi_new.v \
    source/fpga_companion/sdc_mcu_read.v
vvp sim/sdc_spi_ground_truth.vvp
