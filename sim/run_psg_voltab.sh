#!/usr/bin/env bash
# #33 -- the PSG volume path: the 4096x24 product ROM is replaced by a 128x24
# "scale" table (voltab[16][a]) + a (2*sample-31) multiply in rtl/psg.vhd.
#
#   sh sim/run_psg_voltab.sh
#
# Check A: (2g-31)*scale[a] reconstructs voltab[g][a] over all 4096 entries,
#          and the scale ROM is genuinely initialised (not zero-filled).
# Check B: the real rtl/psg.vhd mixer, one channel in DDA mode at full volume,
#          produces a non-zero output that tracks the sample -- the silent stub
#          is gone.
set -euo pipefail
cd "$(dirname "$0")/.."

GHDL="${GHDL:-$HOME/AppData/Local/Microsoft/WinGet/Packages/ghdl.ghdl.ucrt64.mcode_Microsoft.Winget.Source_8wekyb3d8bbwe/bin/ghdl}"
WORK=sim/work_psgvt
mkdir -p "$WORK"

echo "== analyze =="
"$GHDL" -a --std=08 -frelaxed -fsynopsys --workdir="$WORK" \
  rtl/init_pkg.vhd \
  rtl/dprom.vhd \
  rtl/psg.vhd \
  sim/tb_psg_voltab.vhd

echo "== elaborate =="
"$GHDL" -e --std=08 -frelaxed -fsynopsys --workdir="$WORK" tb_psg_voltab

echo "== run =="
"$GHDL" -r --std=08 -frelaxed -fsynopsys --workdir="$WORK" tb_psg_voltab \
  --ieee-asserts=disable --max-stack-alloc=0
