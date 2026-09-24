#!/bin/sh
# #31 round 14 -- CLOSES(sim): the real byte-serial SPI sequence
# sdc_handle_event() sends for its extended STATUS poll (command + 1 dummy
# byte + request byte + 4 lsector bytes) against sdc_mcu_read.v's own
# CMD_STATUS byte_cnt decode, with core_rw_want/core_rw_lsector driven for
# real -- see sim/tb_sdc_mcu_read_corerw_status.v header.
#
#   sh sim/run_sdc_mcu_read_corerw_status.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/sdc_mcu_read_corerw_status.vvp \
    sim/tb_sdc_mcu_read_corerw_status.v \
    source/fpga_companion/sdc_mcu_read.v
vvp sim/sdc_mcu_read_corerw_status.vvp
