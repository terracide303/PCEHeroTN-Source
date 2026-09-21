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

# jcapture.tcl (unmodified, vendored) calls `signal handle SIGINT SIGTERM` at
# its top level for Ctrl-C handling -- a Tclx-style command openocd's built-in
# Jim Tcl interpreter doesn't provide (it's written for a standalone tclsh).
# Shim it here rather than edit the vendored file: openocd's own process-level
# Ctrl-C still aborts the whole thing, it just won't do jcapture's own
# graceful catch-and-exit. No hardware-safety effect either way.
proc signal {args} { }

# Line-buffer stdout: openocd's Tcl channel otherwise block-buffers, so
# nothing appears until the whole script exits or is killed -- unusable for
# a wait that can legitimately run a long time (round 1's own question).
fconfigure stdout -buffering line

# Load jcapture.tcl minus its trailing Ctrl-C boilerplate (the file's own
# last few lines: `signal handle SIGINT SIGTERM` then `catch -signal {
# exit }`). Under openocd's Jim Tcl, that `catch -signal {...}` doesn't wait
# for a real signal the way it does under Tclx/tclsh -- it runs `exit`
# unconditionally the moment this file is sourced, silently killing openocd
# right there (confirmed: nothing after `source` ever ran). It's pure
# Ctrl-C convenience, no effect on capture functionality, so it's dropped
# here rather than in the vendored file on disk, which stays byte-identical
# to upstream.
set loc [file dirname [file normalize [info script]]]
set jcf [open ${loc}/jcapture.tcl r]
set jcapture_src [read $jcf]
close $jcf
set cutpoint [string first "# Make the script interruptable" $jcapture_src]
set jcapture_src [string range $jcapture_src 0 [expr {$cutpoint - 1}]]
# Also drop `fconfigure stdin -blocking 0` (::jcapture::setup's first line):
# openocd's Jim Tcl doesn't support the "ndelay" mode this translates to
# (confirmed: EX "unknown command ndelay"). It exists only so
# ::jcapture::wait_fifofull's own "press enter to abort" poll loop doesn't
# block on `read stdin` -- irrelevant here since this script polls status
# directly instead of calling wait_fifofull (see below), never touching
# stdin at all.
set jcapture_src [string map {"fconfigure stdin -blocking 0" ""} $jcapture_src]
eval $jcapture_src

::jcapture::setup target.tap $capture_fields 0x35ac

puts "Arming on g_resetn rising edge, no lead-in..."
::jcapture::settrigger g_resetn posedge
::jcapture::setleadin 0
::jcapture::capture

# Poll status directly rather than ::jcapture::wait_fifofull (which needs the
# non-blocking stdin config dropped above, for an interactive abort-by-Enter
# feature not usable/needed here). Same flag_full check, bounded and with
# visible progress instead of a silent indefinite block.
set max_wait_s 120
puts "Waiting up to ${max_wait_s}s for g_resetn to rise (0 = never rose in that window,"
puts "not proof it never will -- see #129's own note on what that would mean)."
set triggered 0
for {set i 0} {$i < $max_wait_s} {incr i} {
	set status [::jcapture::getstatus]
	if {[expr "0x$status & $::jcapture::flag_full"] == $::jcapture::flag_full} {
		set triggered 1
		break
	}
	if {$i % 10 == 0} {
		puts "  ...${i}s, status=$status"
		flush stdout
	}
	after 1000
}

if {$triggered} {
	puts "TRIGGERED after ~${i}s. g_resetn DID rise. Collecting the FIFO to round1_reset.vcd"
	::jcapture::wait_busy
	set chan [::jcapture::create_vcd round1_reset.vcd]
	::jcapture::fifo_to_vcd $chan
	puts "Done -- round1_reset.vcd written."
} else {
	puts "TIMED OUT after ${max_wait_s}s with no trigger -- g_resetn did not rise in that window."
	::jcapture::command abort
	puts "Capture aborted cleanly. Re-run with a longer max_wait_s, or treat this as round 1's"
	puts "answer if ${max_wait_s}s is judged long enough: core never leaves reset within it,"
	puts "which points at #121's DQ Setup risk next, not EXT_RAM_SEL/wram_bram."
}
exit
