#!/bin/sh
# #31 round 22 diagnosis -- same combined sequence as run_sdc_reload.sh,
# but against Dennis's own real "Bonk's Adventure (U).pce" content
# (sim/vendor/testdata/bonk.hex) instead of the synthetic byte^0xA5
# pattern. See sim/tb_sdc_reload_bonk.v's own header for the full story.
#
#   sh sim/run_sdc_reload_bonk.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/tb_sdc_reload_bonk.vvp \
    sim/tb_sdc_reload_bonk.v \
    rtl/rom_loader.v \
    rtl/rom_sdc_loader.v \
    rtl/sdc_write_bridge.v \
    rtl/sdc_mcu_buffer.v \
    rtl/pce_sdram_bank2_client.v \
    rtl/pce_sdram_bank2.v \
    source/fpga_companion/wondertang/sd_reader.sv \
    source/fpga_companion/wondertang/sdcmd_ctrl.sv \
    source/fpga_companion/wondertang/crc16.v \
    sim/vendor/sdModel.v \
    sim/vendor/sd_crc_7.v \
    sim/sdram_model.v \
    sim/flash_model.v \
    rtl/flash_reader.v
vvp sim/tb_sdc_reload_bonk.vvp
