#!/bin/sh
# #31 round 8 -- CLOSES(sim), the CORE_RW (fragmentation-safe) sector
# request path -- see sim/tb_rom_sdc_loader_corerw.v's own header.
#
#   sh sim/run_rom_sdc_loader_corerw.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/rom_sdc_loader_corerw.vvp \
    sim/tb_rom_sdc_loader_corerw.v \
    rtl/rom_sdc_loader.v \
    rtl/sdc_mcu_buffer.v \
    source/fpga_companion/wondertang/sd_reader.sv \
    source/fpga_companion/wondertang/sdcmd_ctrl.sv \
    source/fpga_companion/wondertang/crc16.v \
    sim/vendor/sdModel.v \
    sim/vendor/sd_crc_7.v
vvp sim/rom_sdc_loader_corerw.vvp
