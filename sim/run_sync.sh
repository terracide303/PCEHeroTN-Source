#!/bin/sh
# #86 -- pick the sync SOURCE for the chipset VRAM port.
#
#   sh sim/run_sync.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
#
# SYNC_SRC: 0 = controller edge == VDC edge (== tb_vram.v / #85, parity)
#           1 = fixed FRP_CLKRAM free-running  (the SHIPPED frp_* generator)
#           2 = VIDEO_CE-derived, no failsafe
#           3 = VIDEO_CE-derived + failsafe    (THE PICK)
set -e
cd "$(dirname "$0")/.."

SRC="sim/tb_sync.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv sim/sdram_model.v"
run() {  # $1=VDC_CLKRAM $2=SYNC_SRC $3=SYNC_DELAY  [$4=STALL_AT $5=STALL_DOTS]
    iverilog -g2012 -I rtl -o sim/sync.vvp \
        -Ptb_sync.VDC_CLKRAM=$1 -Ptb_sync.SYNC_SRC=$2 -Ptb_sync.SYNC_DELAY=$3 \
        -Ptb_sync.STALL_AT=${4:-0} -Ptb_sync.STALL_DOTS=${5:-0} $SRC
    vvp sim/sync.vvp | grep -E \
      'STALL (start|end)|access coverage|syncs in stall|bad_rd|bad_final|VDC stale|RESULT|watchdog'
}

echo "########## source comparison, no stall  (SYNC_DELAY=3) ##########"
for DC in 16 12 8; do
    case $DC in 16) MHZ=5.37;; 12) MHZ=7.16;; 8) MHZ=10.74;; esac
    echo "---- VDC_CLKRAM=$DC  ($MHZ MHz dot clock) ----"
    for S in 0 1 2 3; do
        printf 'SYNC_SRC=%s : ' "$S"
        run $DC $S 3 | grep -E 'access coverage|bad_final|RESULT' | tr '\n' ' '
        echo
    done
done

echo
echo "########## SYNC_DELAY sweep, the pick (SYNC_SRC=3) ##########"
for DC in 16 12; do
    case $DC in 16) MHZ=5.37;; 12) MHZ=7.16;; esac
    echo "---- VDC_CLKRAM=$DC  ($MHZ MHz) ----"
    for SD in 2 3 4 5; do
        printf 'SYNC_DELAY=%s : ' "$SD"
        run $DC 3 $SD | grep -E 'RESULT' | tr '\n' ' '
        echo
    done
done

echo
echo "########## forced VIDEO_CE stall  (7.16 MHz, 600 dot periods) ##########"
echo "---- SYNC_SRC=2 (VIDEO_CE, NO failsafe) ----"
run 12 2 3 8000 600
echo "---- SYNC_SRC=3 (VIDEO_CE + failsafe -- THE PICK) ----"
run 12 3 3 8000 600
