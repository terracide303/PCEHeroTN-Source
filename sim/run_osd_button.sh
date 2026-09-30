#!/bin/sh
# #177 -- S1 -> sysctrl buttons[1] (OSD button). See sim/tb_osd_button.v.
#
#   sh sim/run_osd_button.sh
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/osd_button.vvp \
    sim/tb_osd_button.v \
    source/fpga_companion/sys_ctrl.v
vvp -n sim/osd_button.vvp

iverilog -g2012 -DNEG_CONTROL -o sim/osd_button_neg.vvp \
    sim/tb_osd_button.v \
    source/fpga_companion/sys_ctrl.v
echo "--- negative control (old active-low reading, expect FAIL) ---"
vvp -n sim/osd_button_neg.vvp
