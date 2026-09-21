# #129 round 1, the cheapest question in this rung: does the WRAM_BRAM=1 core
# ever leave reset at all?
#
# Prerequisite (NOT done by this script, and not something this PC can do --
# see #122/#129): the board must already be flashed with
# compiled/pcehero_nano_tangnano20k_c980231_0x5ACF_jcapture129.fs from the
# Mac. This script only arms and reads the JTAG capture probe already built
# into that bitstream.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round1_reset.tcl"
#
# What it does: arms on g_resetn's rising edge (bit 0 of the capture bus --
# see rtl/pcehero_nano_top.v's #129 comment for the full 32-bit layout) with
# no lead-in, waits (unbounded -- Ctrl-C if it never fires), and if it fires,
# dumps the 1024-sample window around the edge to round1_reset.vcd.
#
# ONE question per round (the gate's own rule, docs/PLAN.md #129) -- this
# script deliberately does not also arm on EXT_RAM_SEL/EXT_RAM_CE (round 2).
# If this triggers, round 2 is a copy of this script with the settrigger line
# changed to ext_ram_ce/ext_ram_wr; if it never triggers within a reasonable
# wait, that itself answers round 1: the core never leaves reset, and #121's
# named DQ Setup risk (-6.991 ns, standing in every WRAM_BRAM=1 build) is the
# next lead, not EXT_RAM_SEL/wram_bram -- see #129's own CLOSES clause.

init
scan_chain

# Field order matches rtl/pcehero_nano_top.v's jcapture_d concatenation
# exactly, LSB (bit 0) first:
set capture_fields {
	{ g_resetn    1 }
	{ ext_ram_ce  1 }
	{ ext_ram_wr  1 }
	{ wram_addr  13 }
	{ ext_ram_do  8 }
	{ wram_dout   8 }
}

set loc [file dirname [file normalize [info script]]]
source ${loc}/jcapture.tcl
::jcapture::setup target.tap $capture_fields 0x35ac

puts "Arming on g_resetn rising edge, no lead-in..."
::jcapture::settrigger g_resetn posedge
::jcapture::setleadin 0
::jcapture::capture

puts "Waiting for the FIFO to fill -- this can take a long time (or forever,"
puts "if the core never leaves reset, which is exactly what round 1 is asking)."
::jcapture::wait_fifofull

puts "Triggered. Collecting the FIFO contents to round1_reset.vcd"
set chan [::jcapture::create_vcd round1_reset.vcd]
::jcapture::fifo_to_vcd $chan

puts "Done."
exit
