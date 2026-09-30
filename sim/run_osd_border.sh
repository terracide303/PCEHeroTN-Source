#!/bin/sh
# #161 -- OSD Border: companion "C" value -> BORDER_EN. See sim/tb_osd_border.v.
#
#   sh sim/run_osd_border.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/osd_border.vvp \
    sim/tb_osd_border.v \
    source/fpga_companion/sys_ctrl.v
vvp -n sim/osd_border.vvp

# Negative control: the same bench with the #161 wiring replaced by RC1's hardwired 0 must FAIL.
iverilog -g2012 -DNEG_CONTROL -o sim/osd_border_neg.vvp \
    sim/tb_osd_border.v \
    source/fpga_companion/sys_ctrl.v
echo "--- negative control (expect FAIL) ---"
vvp -n sim/osd_border_neg.vvp
