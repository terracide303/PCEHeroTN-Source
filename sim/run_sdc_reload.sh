#!/bin/sh
# #31 round 7 -- the combined flash-boot -> OSD-triggered SD-reload sequence,
# real modules throughout (rom_loader.v UNCHANGED-behaviourally,
# rom_sdc_loader.v's own already-proven write-catcher, the new top-level
# arbiter/soft-reset mirrored from rtl/pcehero_nano_top.v). See
# sim/tb_sdc_reload.v's own header for the full story.
#
#   sh sim/run_sdc_reload.sh           flash boot, then SD reload
#   sh sim/run_sdc_reload.sh noflash   #154: no flash copy, CPU held until
#                                      the first SD load_done
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

DEFS=""
[ "$1" = "noflash" ] && DEFS="-DNOFLASH"

iverilog -g2012 $DEFS -o sim/tb_sdc_reload$1.vvp \
    sim/tb_sdc_reload.v \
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
vvp sim/tb_sdc_reload$1.vvp
