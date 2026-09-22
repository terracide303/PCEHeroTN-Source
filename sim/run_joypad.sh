#!/bin/sh
# #32 -- CLOSES(sim): rtl/joypad.v returns the byte the real PC Engine
# joypad I/O-port protocol predicts, for a few buttons -- see sim/tb_joypad.v
# header.
#
#   sh sim/run_joypad.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

export PATH="/c/iverilog/bin:$PATH"

iverilog -g2012 -I rtl -o sim/joypad.vvp \
    sim/tb_joypad.v rtl/joypad.v
vvp sim/joypad.vvp
