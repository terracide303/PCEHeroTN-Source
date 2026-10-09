#!/bin/sh
# #207 -- count line-buffer read/write collisions (UG285 SDP note [1]) in the
# CRT-Lite doubler (dev) and the cae4529 doubler (fed7ab0), real geometry.
#   sh sim/run_sd_collide.sh
set -e
cd "$(dirname "$0")/.."
export PATH="/c/iverilog/bin:$PATH"
PRIM=/c/Gowin/Gowin_V1.9.11.03_Education_x64/IDE/simlib/gw2a/prim_sim.v
OLD=sim/pce_scandoubler_fed7ab0.v
git show fed7ab0:rtl/pce_scandoubler.v > "$OLD"
for dcc in 0 1 2; do
  for crt in 0 1; do
    iverilog -g2012 -DSD_NEW -Ptb_sd_collide.DCC=$dcc -Ptb_sd_collide.CRT=$crt -o sim/sd_collide.vvp \
        sim/tb_sd_collide.v rtl/pce_scandoubler.v rtl/crt_lite_px.v $PRIM 2>/dev/null
    vvp -n sim/sd_collide.vvp | grep collide
  done
  iverilog -g2012 -Ptb_sd_collide.NEW=0 -Ptb_sd_collide.DCC=$dcc -o sim/sd_collide.vvp \
      sim/tb_sd_collide.v "$OLD" 2>/dev/null
  vvp -n sim/sd_collide.vvp | grep collide
done
rm -f "$OLD" sim/sd_collide.vvp
