# #130 round 1: real-hardware test of #121's IO_sdram_dq Setup-timing risk.
#
# Prerequisite (NOT done by this script, and not something this PC can do --
# see #122): the board must already be flashed, from the Mac, with the build
# this ticket produced (rtl/pcehero_nano_top.v: WRAM_BRAM=0, jcapture_probe
# retargeted to clk_ram -- see that file's #130 comment block for the exact
# bus layout and why). This script only arms and reads the JTAG capture
# probe already built into that bitstream. Run tools/jcapture/
# check_flashed_build.tcl first if there's any doubt which build is on the
# board -- it reads jcapture's own capturewidth/capturedepth with no bus
# assumptions (expect capturewidth 55 = 54 real bits + jcapture's own RLE
# flag, capturedepth 10 = 1024 samples, for this ticket's build).
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round1_dq130.tcl"
#
# What it does, and why this shape (see rtl/pcehero_nano_top.v's #130 bus
# comment for the full reasoning): arms on bit 0 (sys_rst_n) rising edge --
# the ONE trigger condition #129 round 1 actually proved reliable on this
# board, everything else jcapture-trigger-related here is still untrusted --
# then reads back the next 1024 real clk_ram cycles UNCONDITIONALLY (no
# gating on latch2_port), same streaming-capture mechanism round1_reset.tcl
# used, and the same proven ::jcapture::fifo_to_csv reader jcapture.tcl
# already provides (RLE-aware -- do NOT hand-roll a replacement, #129's own
# jtag_drsize bug was exactly this kind of bit-level detail going unnoticed).
# #129's own disassembly work found the ROM's first substantial operation
# (the TAI block-copy) lands within tens of cycles of reset release and boot
# code keeps fetching steadily after that, so this window should contain
# many real PORT_ROM samples once filtered.
#
# What this script does NOT do: decide pass/fail, or pick the untriggered
# jcapture_cmd_sample polling #129's round2_freerun.tcl used -- that method
# takes one snapshot per command, and a real ROM read here occupies a single
# clk_ram cycle out of ~129.6M/s: a 500ms-spaced poll would land on
# latch2_port==PORT_ROM by pure chance almost never. It also doesn't decide
# pass/fail -- it writes every sample to round1_dq130.csv (unlike #129's
# round2/round3, whose raw per-sample data was never saved and became
# unrecoverable, RESUME_HERE.md: "the raw per-sample data ... was never
# saved anywhere"). Comparing PORT_ROM entries' {addr,data} against
# roms/game.pce's own known bytes is a separate, offline step -- this
# ticket's own CLOSES criteria needs that comparison spelled out with real
# numbers, not eyeballed from a terminal dump.

init
scan_chain

# Field order matches rtl/pcehero_nano_top.v's jcapture_d concatenation
# exactly, LSB (bit 0) first:
set capture_fields {
	{ sys_rst_n     1 }
	{ latch2_addr  19 }
	{ latch2_port   2 }
	{ sd_data_q    32 }
}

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

puts "Arming on sys_rst_n rising edge, no lead-in..."
::jcapture::settrigger sys_rst_n posedge
::jcapture::setleadin 0
::jcapture::capture

set max_wait_s 120
puts "Waiting up to ${max_wait_s}s for sys_rst_n to rise (0 = never rose in that window)."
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
	puts "TRIGGERED after ~${i}s. sys_rst_n DID rise. Collecting the FIFO to round1_dq130.csv"
	::jcapture::wait_busy
	set chan [open [file join $loc round1_dq130.csv] w]
	puts $chan "idx\tsys_rst_n\tlatch2_addr\tlatch2_port\tsd_data_q"
	::jcapture::fifo_to_csv $chan
	puts "Done -- round1_dq130.csv written."
	puts "Next: offline, filter latch2_port==0x1 (PORT_ROM) rows and compare each"
	puts "{latch2_addr,sd_data_q} against roms/game.pce's own bytes at that"
	puts "physical ROM offset (bank0's sub-address = the ROM's own offset,"
	puts "confirm the exact mapping against pce_sdram_bank2_client.v's rom_addr"
	puts "wiring before trusting it blindly)."
} else {
	puts "TIMED OUT after ${max_wait_s}s with no trigger -- sys_rst_n did not rise in that window."
	::jcapture::command abort
	puts "Capture aborted cleanly."
}
exit
