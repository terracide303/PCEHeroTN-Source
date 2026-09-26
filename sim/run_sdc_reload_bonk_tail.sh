#!/bin/sh
# #31 round 22 diagnosis -- TAIL-END variant of run_sdc_reload_bonk.sh.
# Same combined sequence, but DIRECT-starts at sector 640 (byte 327680)
# so it exercises the LAST 65536 bytes of Bonk's real file instead of the
# first -- same per-sector cost as the original prefix test, extra
# coverage cheaply while the full-file (393216-byte) run continues
# separately. See sim/tb_sdc_reload_bonk_tail.v's own header for the
# address-mapping details.
#
#   sh sim/run_sdc_reload_bonk_tail.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
#
# Uses `vvp -i -n` (unbuffered stdio), NOT a plain `vvp foo.vvp > file`
# redirect -- redirecting vvp's stdout to a file on this Windows machine
# makes stdio fully-buffered, so $display output can sit unflushed for
# HOURS while the process is genuinely still working underneath (looks
# exactly like a hang from the outside). See RESUME_HERE.md's own
# infrastructure-lesson entry, 2026-09-26.
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/tb_sdc_reload_bonk_tail.vvp \
    sim/tb_sdc_reload_bonk_tail.v \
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
vvp -i -n sim/tb_sdc_reload_bonk_tail.vvp
