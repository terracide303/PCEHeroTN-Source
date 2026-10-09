#!/bin/sh
# #162 -- OSD Colours: companion "P" value -> MiSTer palette / Raw RGB. See sim/tb_osd_colours.v.
#
#   sh sim/run_osd_colours.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

# Expected palette, parsed straight from MiSTer's .mif (independent of tools/gen_colour_pal.py).
awk -F'[:;[:space:]]+' '/^[[:space:]]*[0-9a-fA-F]+[[:space:]]*:/ { print $3 }' \
    tools/data/mister_tg16_palette_827d45f.mif > sim/colour_pal_expect.hex
[ "$(wc -l < sim/colour_pal_expect.hex | tr -d ' ')" = 512 ] || { echo "expect hex: not 512 lines"; exit 1; }

SRCS="sim/tb_osd_colours.v source/fpga_companion/sys_ctrl.v rtl/pce_colour_pal.v"

iverilog -g2012 -o sim/osd_colours.vvp $SRCS
vvp -n sim/osd_colours.vvp

# Negative controls: each must FAIL.
echo "--- negative control: no #162 (expect FAIL) ---"
iverilog -g2012 -DNEG_NOPAL -o sim/osd_colours_neg1.vvp $SRCS
vvp -n sim/osd_colours_neg1.vvp
echo "--- negative control: palette addressed {r,g,b} (expect FAIL) ---"
iverilog -g2012 -DNEG_RGB_ORDER -o sim/osd_colours_neg2.vvp $SRCS
vvp -n sim/osd_colours_neg2.vvp
