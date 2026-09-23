#!/bin/sh
# #31 -- CLOSES(sim): source/fpga_companion/sdc_mcu_read.v (CMD 1/3, the
# MCU-initiated read direction) against a real behavioural SD card -- see
# sim/tb_sdc_mcu_read.v header.
#
#   sh sim/run_sdc_mcu_read.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/sdc_mcu_read.vvp \
    sim/tb_sdc_mcu_read.v \
    source/fpga_companion/sdc_mcu_read.v \
    rtl/rom_sdc_loader.v \
    rtl/sdc_mcu_buffer.v \
    source/fpga_companion/wondertang/sd_reader.sv \
    source/fpga_companion/wondertang/sdcmd_ctrl.sv \
    source/fpga_companion/wondertang/crc16.v \
    sim/vendor/sdModel.v \
    sim/vendor/sd_crc_7.v
vvp sim/sdc_mcu_read.vvp
