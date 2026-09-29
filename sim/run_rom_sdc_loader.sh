#!/bin/sh
# #30 -- CLOSES(sim), full pipeline: rtl/rom_sdc_loader.v against a real
# behavioural SD card model -- see sim/tb_rom_sdc_loader.v header.
#
#   sh sim/run_rom_sdc_loader.sh        # plain 1024-byte file
#   sh sim/run_rom_sdc_loader.sh hdr    # #137: 512-byte copier header skipped
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

DEFS=""
[ "$1" = "hdr" ] && DEFS="-DHDR"

iverilog -g2012 $DEFS -o sim/rom_sdc_loader.vvp \
    sim/tb_rom_sdc_loader.v \
    rtl/rom_sdc_loader.v \
    rtl/sdc_mcu_buffer.v \
    source/fpga_companion/wondertang/sd_reader.sv \
    source/fpga_companion/wondertang/sdcmd_ctrl.sv \
    source/fpga_companion/wondertang/crc16.v \
    sim/vendor/sdModel.v \
    sim/vendor/sd_crc_7.v
vvp sim/rom_sdc_loader.vvp
