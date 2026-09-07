#!/bin/sh
# #106 -- the HDMI genlock (pce_video.v RESYNC path). Models a free-running
# 480p HDMI generator on clk_pixel + a source frame on clk_sys (route B rate),
# and checks: the toggle CDC is lossless, the resync is quiet when the rates
# match, and under drift it corrects periodically -- never on consecutive
# frames (the failure that killed the HDMI signal), always out of the guard
# band.
#
#   sh sim/run_pce_video.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."
export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -Wall -o sim/pce_video.vvp sim/tb_pce_video.v rtl/pce_video.v
vvp sim/pce_video.vvp | grep -E 'PHASE|FAIL|PASS|====' || true
