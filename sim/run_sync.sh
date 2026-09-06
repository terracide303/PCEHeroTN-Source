#!/bin/sh
# #86 decided the chipset sync source; #24 shipped it in rtl/pce_sdram_ctrl.v.
# This re-runs the evidence against the RTL: `sync` = video_ce edge OR a
# free-running failsafe (FAILSAFE_CLKRAM clk_ram).
#
#   sh sim/run_sync.sh
#
# Needs iverilog / vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."

SRC="sim/tb_sync.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv sim/sdram_model.v"
run() {  # $1=VDC_CLKRAM $2=SYNC_DELAY $3=FAILSAFE_CLKRAM [$4=STALL_AT $5=STALL_DOTS]
    iverilog -g2012 -I rtl -o sim/sync.vvp \
        -Ptb_sync.VDC_CLKRAM=$1 -Ptb_sync.SYNC_DELAY=$2 \
        -Ptb_sync.FAILSAFE_CLKRAM=$3 \
        -Ptb_sync.STALL_AT=${4:-0} -Ptb_sync.STALL_DOTS=${5:-0} $SRC
    vvp sim/sync.vvp | grep -E \
      'STALL (start|end)|access coverage|syncs in stall|bad_rd|bad_final|VDC stale|RESULT|watchdog'
}

echo "########## coherence, no stall, SYNC_DELAY=3, failsafe=20 ##########"
for DC in 16 12 8; do
    case $DC in 16) MHZ=5.37;; 12) MHZ=7.16;; 8) MHZ=10.74;; esac
    printf -- "---- VDC_CLKRAM=%s  (%s MHz) : " "$DC" "$MHZ"
    run $DC 3 20 | grep -E 'access coverage|bad_final|RESULT' | tr '\n' ' '
    echo
done

echo
echo "########## SYNC_DELAY sweep (failsafe=20, no stall) ##########"
for DC in 16 12; do
    case $DC in 16) MHZ=5.37;; 12) MHZ=7.16;; esac
    echo "---- VDC_CLKRAM=$DC  ($MHZ MHz) ----"
    for SD in 2 3 4 5; do
        printf 'SYNC_DELAY=%s : ' "$SD"
        run $DC $SD 20 | grep -E 'RESULT' | tr '\n' ' '
        echo
    done
done

echo
echo "########## forced VIDEO_CE stall  (7.16 MHz, 600 dot periods) ##########"
echo "---- failsafe ENABLED (FAILSAFE_CLKRAM=20 -- the shipped RTL) ----"
run 12 3 20 8000 600
echo "---- failsafe DISABLED (FAILSAFE_CLKRAM=1000000 -- shows sync-death) ----"
run 12 3 1000000 8000 600
