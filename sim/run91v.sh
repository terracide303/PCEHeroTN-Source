#!/bin/sh
# #94 -- tb_vram91.v: real pce_sdram_ctrl + real sdram.sv, huc6270 1-dot
# read-latch checker + active p2 port. See the file header.
#   sh sim/run91v.sh              # default: P2_BUSY=1
#   P2_BUSY=0 REFR_OFF=1 sh sim/run91v.sh
# Needs iverilog/vvp on PATH (C:\iverilog\bin here).
set -e
cd "$(dirname "$0")/.."
PATH="/c/iverilog/bin:$PATH"
P2_BUSY="${P2_BUSY:-1}"; REFR_OFF="${REFR_OFF:-0}"; SD="${SYNC_DELAY:-3}"; DC="${DOT_CLKRAM:-12}"
RH="${RD_HOLD:-1}"; AP="${ADDR_PHASE:-1}"; VB="${VADDR_BYPASS:-0}"
iverilog -g2012 -I rtl -o sim/vram91.vvp \
  -Ptb_vram91.DOT_CLKRAM=$DC -Ptb_vram91.SYNC_DELAY=$SD \
  -Ptb_vram91.P2_BUSY=$P2_BUSY -Ptb_vram91.REFR_OFF=$REFR_OFF \
  -Ptb_vram91.RD_HOLD=$RH -Ptb_vram91.ADDR_PHASE=$AP -Ptb_vram91.VADDR_BYPASS=$VB \
  sim/tb_vram91.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv sim/sdram_model.v
vvp sim/vram91.vvp
