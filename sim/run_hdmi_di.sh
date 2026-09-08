#!/bin/sh
# #34 rung 3 -- the HDMI data-island layer (rtl/pce_hdmi_di.v).
#
# Feeds pce_hdmi_di a raster of the exact shape pce_scandoubler emits (real
# 910-tick geometry) and checks the data-island TIMING: mode range, the rebuilt
# local raster staying locked, the video period tracking DE, the DI window
# sitting only in the front porch at N=1 x 32 ticks, 2-wide video guards before
# video, one packet_enable per line, and the phase-accumulator clk_audio landing
# at 48 kHz.
#
#   sh sim/run_hdmi_di.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).  Uses sim/hdmi_pkt_stub.v
# for the two packet modules -- iverilog cannot elaborate the real
# packet_picker.sv (2D unpacked-array ports); Gowin still synthesises them.
set -e
cd "$(dirname "$0")/.."
export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -Wall -o sim/hdmi_di.vvp \
    sim/tb_hdmi_di.v rtl/pce_hdmi_di.v sim/hdmi_pkt_stub.v
vvp sim/hdmi_di.vvp | grep -E 'PASS|FAIL|====|----|periods|guards|lines|clk_audio|cx-lock' || true
