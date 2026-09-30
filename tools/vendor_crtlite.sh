#!/bin/sh
# #133: copy CRTLiteTN's beam kernel into rtl/crt_lite_px.v, with its table
# include (crt_lite_lut.svh) inlined so the build needs no include path.
#
#   sh tools/vendor_crtlite.sh [path/to/CRTLiteTN]     (default ../CRTLiteTN)
#
# The kernel is BUILT and PROVEN in CRTLiteTN (bit-exact against its model,
# sim/tb_crt_lite.v + compare.py); do not edit the copy here -- change it
# there and re-run this. The header names the commit it came from.
set -e
cd "$(dirname "$0")/.."
SRC=${1:-../CRTLiteTN}
REV=$(git -C "$SRC" rev-parse --short HEAD)
DIRTY=$(git -C "$SRC" status --porcelain -- rtl/crt_lite_px.v rtl/crt_lite_lut.svh)
[ -z "$DIRTY" ] || { echo "CRTLiteTN kernel files have uncommitted changes -- commit them first"; exit 1; }

{
    echo "// VENDORED from CRTLiteTN $REV (rtl/crt_lite_px.v + rtl/crt_lite_lut.svh)"
    echo "// by tools/vendor_crtlite.sh -- do not edit here, change it in CRTLiteTN."
    awk -v svh="$SRC/rtl/crt_lite_lut.svh" '
        /^[ \t]*`include "crt_lite_lut.svh"/ { while ((getline l < svh) > 0) print l; next }
        { print }' "$SRC/rtl/crt_lite_px.v"
} > rtl/crt_lite_px.v
echo "rtl/crt_lite_px.v <- CRTLiteTN $REV"
