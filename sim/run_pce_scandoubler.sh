#!/bin/sh
# #106 -- the console-timed scandoubler (rtl/pce_scandoubler.v). Feeds it a
# synthetic PC Engine video stream (huc6260 DOTCLOCK="00", 262<->263 line
# fields) and checks the output frame tracks the source field 1:1 with zero
# accumulating drift -- the property a rolling raster violates -- plus stable
# DE-line count and vertical doubling.
#
#   sh sim/run_pce_scandoubler.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."
export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -Wall -o sim/pce_scandoubler.vvp \
    sim/tb_pce_scandoubler.v rtl/pce_scandoubler.v rtl/crt_lite_px.v \
    /c/Gowin/Gowin_V1.9.11.03_Education_x64/IDE/simlib/gw2a/prim_sim.v
vvp sim/pce_scandoubler.vvp | grep -E 'PASS|FAIL|====|----|src |out |DE-|oy_max|V-double|dcc=|content lines|MISMATCH|visible|hidden|taps|kernel pixels' || true

# #133 round 3: again with clk_pixel starting 3 source lines after clk_sys (the
# reader must still find the writer's lane; round 2 did not, on hardware).
echo "---- again, clk_pixel starting 3 lines late ----"
iverilog -g2012 -Wall -Ptb_pce_scandoubler.PIX_LATE_LINES=3 -o sim/pce_scandoubler_late.vvp \
    sim/tb_pce_scandoubler.v rtl/pce_scandoubler.v rtl/crt_lite_px.v \
    /c/Gowin/Gowin_V1.9.11.03_Education_x64/IDE/simlib/gw2a/prim_sim.v
vvp sim/pce_scandoubler_late.vvp | grep -E 'PASS|FAIL|taps|MISMATCH' || true
