#!/bin/sh
# #158 -- OSD Reset: companion "R" bit -> core_reset. See sim/tb_osd_reset.v.
#
#   sh sim/run_osd_reset.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -o sim/osd_reset.vvp \
    sim/tb_osd_reset.v \
    source/fpga_companion/sys_ctrl.v
vvp -n sim/osd_reset.vvp

# Negative control: the same bench with the #158 OR removed must FAIL.
iverilog -g2012 -DNEG_CONTROL -o sim/osd_reset_neg.vvp \
    sim/tb_osd_reset.v \
    source/fpga_companion/sys_ctrl.v
echo "--- negative control (expect FAIL) ---"
vvp -n sim/osd_reset_neg.vvp
