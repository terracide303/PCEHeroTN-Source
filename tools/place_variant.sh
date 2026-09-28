#!/bin/sh
# #142 (for #32): emit a placement-only variant of build_nano.tcl.
#
# Same file list, same RTL, same SDC -- only the Gowin place/route effort
# options and the output name change, so any difference in the bitstream is
# layout, not logic. Used to find a layout of 7c5db36 that boots (7c5db36 as
# built by #139 black-screens; 4ac1df2, which differs only in the pad nibble,
# boots). Not a fix -- #121 is the durable one.
#
#   sh tools/place_variant.sh A    # -place_option 1, -route_option 2
#   sh tools/place_variant.sh B    # -place_option 0, -route_option 2
#   sh tools/place_variant.sh C    # -place_option 2, -route_option 1
#   gw_sh.exe build_nano_pv<X>.tcl
#
# Writes build_nano_pv<X>.tcl in the repo root (gitignored by the rule below
# in .gitignore); output base name pcehero_nano_pv<X>.

set -e
v="$1"
case "$v" in
  A) p=1; r=2 ;;
  B) p=0; r=2 ;;
  C) p=2; r=1 ;;
  *) echo "usage: $0 A|B|C" >&2; exit 1 ;;
esac

cd "$(dirname "$0")/.."
sed -e "s/^set_option -output_base_name pcehero_nano_tangnano20k\$/set_option -output_base_name pcehero_nano_pv$v/" \
    -e "s/^set_option -place_option 2\$/set_option -place_option $p/" \
    -e "s/^set_option -route_option 2\$/set_option -route_option $r/" \
    build_nano.tcl > "build_nano_pv$v.tcl"

# Refuse if any of the three lines did not match -- a silent no-op would
# rebuild 7c5db36 exactly and waste a Dennis trial.
grep -q "^set_option -output_base_name pcehero_nano_pv$v\$" "build_nano_pv$v.tcl"
grep -q "^set_option -place_option $p\$" "build_nano_pv$v.tcl"
grep -q "^set_option -route_option $r\$" "build_nano_pv$v.tcl"
echo "build_nano_pv$v.tcl: place_option $p, route_option $r"
diff --strip-trailing-cr build_nano.tcl "build_nano_pv$v.tcl" || true
