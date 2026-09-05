#!/bin/sh
# #85 -- chipset-port VRAM access across all three dot clocks + SYNC_DELAY sweep.
# Writes the numbers to sim/vram_results.txt is done by hand from this output.
#
#   sh sim/run_vram.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

SRC="sim/tb_vram.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv sim/sdram_model.v"
run() {  # $1=DOT_CLKRAM  $2=SYNC_DELAY
    iverilog -g2012 -I rtl -o sim/vram.vvp \
        -Ptb_vram.DOT_CLKRAM=$1 -Ptb_vram.SYNC_DELAY=$2 $SRC
    vvp sim/vram.vvp | grep -E 'DOT_CLKRAM|dropped|serve ratio|bad_rd|bad_final|RESULT|watchdog'
}

echo "########## correctness at the shipping SYNC_DELAY = 4 ##########"
for DC in 16 12 8; do
    echo "---- DOT_CLKRAM=$DC ----"
    run $DC 4
done

echo
echo "########## SYNC_DELAY sweep ##########"
for DC in 16 12 8; do
    echo "---- DOT_CLKRAM=$DC ----"
    for SD in 2 3 4 5 6 7 8 9; do
        printf 'SYNC_DELAY=%s : ' "$SD"
        run $DC $SD | grep -E 'serve ratio|RESULT' | tr '\n' ' '
        echo
    done
done

echo
echo "########## Etron sdr2mx32 cross-check (short frame) ##########"
iverilog -g2012 -DETRON -I rtl -o sim/vram_etron.vvp \
    -Ptb_vram.DOT_CLKRAM=12 -Ptb_vram.SYNC_DELAY=4 \
    -Ptb_vram.NDOTS=6000 -Ptb_vram.NWRITES=800 \
    sim/tb_vram.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv sim/sdr2mx32.v
vvp sim/vram_etron.vvp | grep -vE '^at time' | \
    grep -E 'DOT_CLKRAM|dropped|serve ratio|bad_rd|bad_final|RESULT|watchdog'
