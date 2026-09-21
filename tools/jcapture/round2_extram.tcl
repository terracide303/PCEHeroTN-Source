# #129 round 2: does EXT_RAM_SEL/EXT_RAM_CE ever assert -- i.e. does the CPU
# ever actually reach a work-RAM access before whatever locks the boot up?
#
# Prerequisite: the board must be flashed with
# compiled/pcehero_nano_tangnano20k_d27a0a3_0x7C63_jcapture129fix.fs (the
# userwidth-fixed build -- see round1_reset.tcl's own header for why the
# earlier c980231 build's captures aren't trustworthy).
#
# Round 1 already answered its own question with this same fixed build: yes,
# the core leaves reset, in under a second (round1_reset.vcd). Its own
# captured window (the ~16k cycles right after the reset-release trigger)
# happened to show EXT_RAM_CE never asserting, but that window is short and
# tied to a different trigger condition -- not a deliberate, patient answer
# to round 2's own question. This script is that deliberate answer: arms
# directly on EXT_RAM_CE's own rising edge instead.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round2_extram.tcl"
#
# What it does: arms on ext_ram_ce's rising edge (bit 1 of the capture bus --
# see rtl/pcehero_nano_top.v's #129 comment for the full 32-bit layout) with
# a 50% lead-in (jcapture's leadin=2 -- half the 1024-sample window is
# BEFORE the trigger, half after, so the capture shows both what led up to
# the first EXT_RAM_SEL assertion and wram_bram's own addr/we/dout right
# after it -- exactly what #129's CLOSES clause for this round asks for).
# Waits up to 120s (adjust max_wait_s below for a longer boot-settle window),
# dumps to round2_extram.vcd if it fires.
#
# ONE question per round (the gate's own rule, docs/PLAN.md #129) -- this
# script only arms on EXT_RAM_CE, not combined with anything else.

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
# a wait that can legitimately run a long time.
fconfigure stdout -buffering line

# Load jcapture.tcl minus its trailing Ctrl-C boilerplate (the file's own
# last few lines: `signal handle SIGINT SIGTERM` then `catch -signal {
# exit }`). Under openocd's Jim Tcl, that `catch -signal {...}` doesn't wait
# for a real signal the way it does under Tclx/tclsh -- it runs `exit`
# unconditionally the moment this file is sourced, silently killing openocd
# right there. It's pure Ctrl-C convenience, no effect on capture
# functionality, so it's dropped here rather than in the vendored file on
# disk, which stays byte-identical to upstream.
set loc [file dirname [file normalize [info script]]]
set jcf [open ${loc}/jcapture.tcl r]
set jcapture_src [read $jcf]
close $jcf
set cutpoint [string first "# Make the script interruptable" $jcapture_src]
set jcapture_src [string range $jcapture_src 0 [expr {$cutpoint - 1}]]
# Also drop `fconfigure stdin -blocking 0` (::jcapture::setup's first line):
# openocd's Jim Tcl doesn't support the "ndelay" mode this translates to. It
# exists only for ::jcapture::wait_fifofull's own "press enter to abort"
# poll loop -- irrelevant here since this script polls status directly
# instead (see below), never touching stdin at all.
set jcapture_src [string map {"fconfigure stdin -blocking 0" ""} $jcapture_src]
eval $jcapture_src

::jcapture::setup target.tap $capture_fields 0x35ac

# Value match instead of posedge this time: the posedge trigger fired
# instantly both before and after a power-cycle while the dumped waveform
# never showed ext_ram_ce at 1 even once -- a real contradiction, most likely
# jcapture's edge-detector spuriously matching on its very first evaluated
# cycle (comparing against prev's post-reset value before any real sample
# has been seen) rather than a genuine edge. A plain value match sidesteps
# that whole ambiguity: it only fires when the bit is actually observed at 1.
puts "Arming on ext_ram_ce (EXT_RAM_SEL) == 1 (value match, not edge), 50% lead-in..."
::jcapture::settrigger ext_ram_ce 0x1
::jcapture::setleadin 2
::jcapture::capture

# Poll status directly rather than ::jcapture::wait_fifofull (see comment
# above on why). Same flag_full check, bounded and with visible progress
# instead of a silent indefinite block.
set max_wait_s 120
puts "Waiting up to ${max_wait_s}s for EXT_RAM_SEL to assert (0 = never asserted in that"
puts "window, not proof it never will)."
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
	puts "TRIGGERED after ~${i}s. EXT_RAM_SEL DID assert. Collecting the FIFO to round2_extram.vcd"
	::jcapture::wait_busy
	set chan [::jcapture::create_vcd round2_extram.vcd]
	::jcapture::fifo_to_vcd $chan
	puts "Done -- round2_extram.vcd written."
} else {
	puts "TIMED OUT after ${max_wait_s}s with no trigger -- EXT_RAM_SEL did not assert in that window."
	::jcapture::command abort
	puts "Capture aborted cleanly. This rules out EXT_RAM_SEL/wram_bram within the tested window"
	puts "and points at #121's DQ Setup risk (-6.991 ns, standing in every WRAM_BRAM=1 build) as"
	puts "the next lead -- see #129's own CLOSES clause, outcome (b)."
}
exit
