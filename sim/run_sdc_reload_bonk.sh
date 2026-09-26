#!/bin/sh
# #31 round 22 diagnosis -- same combined sequence as run_sdc_reload.sh,
# but against Dennis's own real "Bonk's Adventure (U).pce" content
# (sim/vendor/testdata/bonk.hex) instead of the synthetic byte^0xA5
# pattern. See sim/tb_sdc_reload_bonk.v's own header for the full story.
#
#   sh sim/run_sdc_reload_bonk.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
#
# Uses `vvp -i -n` (unbuffered stdio) -- redirecting vvp's stdout to a
# file on this Windows machine makes stdio fully-buffered, so $display
# output can sit unflushed for HOURS while the process is genuinely
# still working underneath (looks exactly like a hang from the outside,
# cost this ticket a real 7-hour dead end). See RESUME_HERE.md's own
# infrastructure-lesson entry, 2026-09-26.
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
vvp -i -n sim/tb_sdc_reload_bonk.vvp
