# #129 round 4: does the CPU ever reach $e22b's JMP ($200e), and if so, what
# does wram_addr $0e/$0f actually read back as?
#
# Theory being tested (RESUME_HERE.md, "a concrete, falsifiable root-cause
# candidate"): $e22b (called ~37 times early in boot, from the $01f0 loop) is
# JMP ($200e) -- an absolute-indirect jump reading its own target from inside
# the TAI's 8KB destination range ($2000-3FFF, wram_bram's range at
# WRAM_BRAM=1). The TAI's own source data says $200e/$200f should hold
# "da 5a" (little-endian $5ada, confirmed real code by disassembly). If the
# TAI transfer never reaches wram_bram (consistent with EXT_RAM_SEL never
# asserting in round 1's original ~378us window), this vector reads back as
# something else -- this capture checks what.
#
# Needs NO rebuild: reuses the ALREADY-BUILT, already-flashable
# compiled/pcehero_nano_tangnano20k_d27a0a3_0x7C63_jcapture129fix.fs bitstream
# and its existing 32-bit capture bus (g_resetn/ext_ram_ce/ext_ram_wr/
# wram_addr/ext_ram_do/wram_dout) -- the same bus round1_reset.tcl already
# uses, just with subsampling enabled to cover a longer real-time window than
# round 1's own ~378us (1024 samples with no gap between them). g_resetn is
# the one trigger mechanism already proven reliable (round 1) -- this does
# NOT touch the untrusted EXT_RAM_SEL/ext_ram_ce trigger path.
#
# Subsampling: schedule=5 (sample every 6th clk_sys cycle) rather than the
# field's max (63). Chosen against a fact this project already established,
# not guessed: wram_bram.vhd's own header says EXT_RAM_CE/etc. are LEVELS
# held for the CPU's whole memory cycle, ">= 6 clk_sys" -- so a 6-cycle
# sample period is the LARGEST subsample schedule that still GUARANTEES
# catching any real wram access (worst case, exactly one sample lands inside
# a minimum-length 6-cycle window). A larger schedule (e.g. 63, covering more
# real time nominally) would risk silently missing the one access this round
# is actually looking for -- most of a 6-cycle pulse could fall entirely
# between two samples 64 cycles apart. Even at schedule=5, real coverage
# extends well past round 1's ~378us (which used schedule=0, one sample per
# cycle): the FIFO's own run-length compression (unaffected by subsampling)
# still collapses long steady stretches -- e.g. reset staying high, ce
# staying low -- into few entries, same mechanism round 1 relied on.
#
# Prerequisite (NOT done by this script, and not something this PC can do --
# see #122): the board must already be flashed with
# compiled/pcehero_nano_tangnano20k_d27a0a3_0x7C63_jcapture129fix.fs from the
# Mac. This script only arms and reads the JTAG capture probe already built
# into that bitstream.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round4_e22b_vector.tcl"
#
# ONE question per round (the gate's own rule): does the CPU ever access
# wram_addr $0e/$0f, and if so what does it read. Nothing else combined in.

init
scan_chain

# Field order matches rtl/pcehero_nano_top.v's jcapture_d concatenation at
# commit d27a0a3, LSB (bit 0) first -- identical to round1_reset.tcl's list.
set capture_fields {
	{ g_resetn    1 }
	{ ext_ram_ce  1 }
	{ ext_ram_wr  1 }
	{ wram_addr  13 }
	{ ext_ram_do  8 }
	{ wram_dout   8 }
}

# jcapture.tcl (unmodified, vendored) calls `signal handle SIGINT SIGTERM` at
# its top level -- a Tclx-style command openocd's Jim Tcl doesn't provide.
# Same shim as round1_reset.tcl, for the same reason.
proc signal {args} { }
fconfigure stdout -buffering line

set loc [file dirname [file normalize [info script]]]
set jcf [open ${loc}/jcapture.tcl r]
set jcapture_src [read $jcf]
close $jcf
set cutpoint [string first "# Make the script interruptable" $jcapture_src]
set jcapture_src [string range $jcapture_src 0 [expr {$cutpoint - 1}]]
set jcapture_src [string map {"fconfigure stdin -blocking 0" ""} $jcapture_src]
eval $jcapture_src

::jcapture::setup target.tap $capture_fields 0x35ac

puts "Setting subsample schedule to 5 (sample every 6th cycle) -- matched to wram_bram.vhd's own"
puts "documented >=6-cycle access width, so no real access can fall entirely between samples."
::jcapture::setsubsample 5

puts "Arming on g_resetn rising edge, no lead-in..."
::jcapture::settrigger g_resetn posedge
::jcapture::setleadin 0
::jcapture::capture

set max_wait_s 120
puts "Waiting up to ${max_wait_s}s for g_resetn to rise (0 = never rose in that window,"
puts "not proof it never will)."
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
	puts "TRIGGERED after ~${i}s. Collecting the FIFO to round4_e22b_vector.vcd"
	::jcapture::wait_busy
	set chan [::jcapture::create_vcd round4_e22b_vector.vcd]
	::jcapture::fifo_to_vcd $chan
	puts "Done -- round4_e22b_vector.vcd written. Check wram_addr for 0e/0f while ext_ram_ce=1,"
	puts "and what wram_dout reads at that same sample (expect da then 5a if the TAI reached it)."
} else {
	puts "TIMED OUT after ${max_wait_s}s with no trigger -- g_resetn did not rise. This would be"
	puts "a surprise (round 1 already confirmed it rises in under a second) -- re-check the flash."
	::jcapture::command abort
}
exit
