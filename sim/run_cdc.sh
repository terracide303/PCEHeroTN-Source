#!/usr/bin/env bash
# ticket #71 -- confirm the CPU-port handshake CDC in simulation.
#
#   rom_loader @ clk_sys (43.2 MHz),  pce_sdram_ctrl CPU-port FSM @ clk_ram
#   (86.4 MHz), real 1:2 ratio, exactly as pcehero_nano_top wires them.
#   The 7 handshake wires (ram_req ram_addr ram_din ram_write / ram_busy
#   ram_dout_w ram_dout) cross with NO synchroniser (pcehero_nano_top.v:601-605).
#
#   PHI = where the build lands the clk_ram edge vs clk_sys, ps, over one
#         clk_ram period [0..11574]. Fixed per build, unconstrained at design
#         time (PLL phase cfg + P&R + PVT). No synchroniser pins it anywhere.
#   HAZ = receiving-flop setup/hold aperture, ps. A crossing signal that last
#         changed within HAZ of the capture edge is delivered per-bit
#         old-or-new (seeded) -- a flop still resolving after a setup violation,
#         the effect Icarus's zero-delay `<=` omits. HAZ=0 == clean 1-FF
#         resample == tb_romload.v behaviour (the control).
#
# Measured margin vs PHI (HAZ=0):
#     ram_busy / ram_dout_w  ->  clk_sys :  ~ 5787 - PHI   ps   (min near PHI=5787)
#     ram_req  / ram_addr    ->  clk_ram :  ~ |PHI - 5787| ps   (min near PHI=6000)
# There is no PHI where BOTH crossings clear ~1 ns.
#
# Usage:  sim/run_cdc.sh          # the sweep      sim/run_cdc.sh build
set -u
cd "$(dirname "$0")/.."
export PATH="/c/iverilog/bin:$PATH"
VVP=${VVP:-/tmp/tb_cdc.vvp}

iverilog -g2012 -o "$VVP" -I rtl \
  sim/tb_cdc.v rtl/rom_loader.v rtl/flash_reader.v rtl/pce_sdram_ctrl.v \
  source/nanomig/sdram.sv sim/sdram_model.v sim/flash_model.v || exit 1
[ "${1:-}" = build ] && exit 0

run () { # PHI HAZ SEED [extra]
  local out; out=$(vvp "$VVP" +PHI=$1 +HAZ=$2 +SEED=$3 ${4:-} 2>&1 | grep -v CENSUS)
  local mm ap mb mr ml
  mm=$(echo "$out" | grep -oE 'mismatches    : [0-9]+' | grep -oE '[0-9]+$')
  ap=$(echo "$out" | grep -oE 'clk_ram->clk_sys [0-9]+   clk_sys->clk_ram [0-9]+' | grep -oE '[0-9]+' | paste -sd/ -)
  mb=$(echo "$out" | grep 'ram_busy   ->' | grep -oE '[0-9]+\.[0-9]+ ns' | head -1)
  mr=$(echo "$out" | grep 'ram_addr   ->' | grep -oE '[0-9]+\.[0-9]+ ns' | head -1)
  ml=$(echo "$out" | grep 'ram_dout_w @ LATCH' | grep -oE '[0-9]+\.[0-9]+ ns' | head -1)
  printf 'PHI=%-6s HAZ=%-4s SEED=%-3s %-6s | ' "$1" "$2" "$3" "${4:-}"
  if echo "$out" | grep -qE 'FROZEN|never finished'; then
     echo "FROZEN: $(echo "$out" | grep -E 'FROZEN|never finished' | head -1 | tr -s ' ' | cut -c1-80)"
  else
     printf 'mm=%-5s aper(c2s/s2c)=%-12s margin busy=%-9s addr=%-9s LATCH=%s\n' \
            "${mm:-?}" "${ap:-0/0}" "${mb:-?}" "${mr:-?}" "${ml:-?}"
  fi
}

echo "===== CONTROLS (HAZ=0 == tb_romload.v -- must be mm=0) ====="
for PHI in 0 3000 5787 6000 9000; do run $PHI 0 1; done
echo

echo "===== FORWARD crossing hot band: ram_busy/ram_dout_w -> clk_sys ====="
echo "      (PHI -> 5787 ; margin = 5787-PHI)"
for PHI in 4800 5400 5700 5787; do run $PHI 300 1; done
echo

echo "===== REVERSE crossing hot band: ram_req/ram_addr -> clk_ram ====="
echo "      (PHI ~ 6000 ; margin ~ 213 ps) -- THE NAMED FAILURE"
for HAZ in 0 120 250 600; do
  for PHI in 5900 6000 6100 6300; do run $PHI $HAZ 1; done
  echo
done

echo "===== PHI=6000 HAZ=250, power-up to power-up (seed sweep) ====="
for S in 1 2 3 4 5 6 7 8; do run 6000 250 $S; done
echo

echo "===== +SYNC : the ticket #72 fix (2-FF sync + data hold) -- both hot bands ====="
for PHI in 5787 6000 6100; do run $PHI 600 1 +SYNC; done
