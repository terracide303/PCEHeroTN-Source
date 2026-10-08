#!/bin/sh
# #227 -- CAS latency 3 at 129.6 MHz (3:1) vs the shipped CAS 2 at 86.4 MHz (2:1).
# Same RTL, same game image; only `define CL3 differs. Per config:
#   tput  -- back-to-back reads (old metric: clk_sys per byte)
#   seq   -- CPU-paced (6 clk_sys per read, HuC6280 at 7.16 MHz), sequential
#   jumpy -- CPU-paced, every 37th read branches +151 (demand misses)
# CPU-paced runs print stall clk_sys = time real hardware would not spend.
#   sh sim/run_cl3_compare.sh            (results in sim/cl3_compare/*.log)
set -e
cd "$(dirname "$0")/.."
export PATH="/c/iverilog/bin:$PATH"
OUT=sim/cl3_compare; mkdir -p $OUT
SRC="sim/tb_romload_bank2.v rtl/rom_loader.v rtl/flash_reader.v \
     rtl/pce_sdram_bank2_client.v rtl/pce_sdram_bank2.v sim/sdram_model.v sim/flash_model.v"
for cl in CL2 CL3; do
  X=""; [ $cl = CL3 ] && X="-DCL3"
  iverilog -g2012 -I rtl $X           -o $OUT/${cl}_tput.vvp  $SRC
  iverilog -g2012 -I rtl $X -DCPU_PACED -o $OUT/${cl}_seq.vvp   $SRC
  iverilog -g2012 -I rtl $X -DCPU_PACED -DJUMPY -o $OUT/${cl}_jumpy.vvp $SRC
done
for v in $OUT/*.vvp; do vvp $v > ${v%.vvp}.log 2>&1 & done
wait
grep -H -E "RESULT|mismatches|PASS|FAIL" $OUT/*.log | grep -v CENSUS
