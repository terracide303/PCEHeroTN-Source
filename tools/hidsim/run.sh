#!/bin/sh
# Run FPGA-Companion's hidparser against this pad's real report descriptor, on the
# Mac, no board and no firmware build.
#
# hidparser.c is COPIED here byte-identical (verified below) rather than edited,
# so the harness provably runs the shipped code. Two host-only accommodations,
# neither of which touches parser logic:
#   * CONTROLLERDB_ATTR emptied -- its ELF section attribute is invalid on mach-o.
#   * a stub menu.h beside the copy -- the real one pulls osd.h -> spi.h -> FreeRTOS.h.
#     hidparser.c uses menu.h only for MENU_EVENT_* consumer-key codes.
SRC=$HOME/FPGA-Companion/src
cp "$SRC/hidparser.c" ./hidparser_copy.c
a=$(md5 -q "$SRC/hidparser.c"); b=$(md5 -q ./hidparser_copy.c)
[ "$a" = "$b" ] || { echo "FAIL  copy differs from the firmware source"; exit 1; }
echo "hidparser.c md5 $a (identical to the firmware tree)"
clang -O0 -g -Wall -Wno-unused-function -Wno-unused-variable \
      -DCONTROLLERDB_ATTR= -DCONTROLLERDB_STR_ATTR= \
      -I . -I "$SRC" \
      hidsim.c hidparser_copy.c -o hidsim "$@" 2>&1 | grep -v "^ *[0-9]* |" | head -20
[ -x ./hidsim ] || { echo "FAIL  build failed"; exit 1; }
echo
./hidsim
