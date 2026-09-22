# #130 round 2: independent cross-check of round 1's finding.
#
# Round 1 (tools/jcapture/round1_dq130.tcl) found bits 0/1/3/5/7/13 of
# sd_data_q (rtl/pce_sdram_bank2.v) stuck at 1, 100% of the time, across the
# WHOLE ~180us capture window, cross-checked byte-for-byte against
# roms/game.pce. Ruled out the inactive `memory` engine contending for the
# shared IO_sdram_dq pad (its own sd_dq write-enable is provably dead given
# ram_req/vram_write forced 0 at SDRAM_BANK2=1 -- traced in the RTL, not
# guessed). Still open: is this real hardware behaviour on those 6 DQ lines,
# or something specific to sd_data_q/the new capture pipeline this ticket
# added?
#
# This round adds g10_dq_l (rtl/pcehero_nano_top.v ~line 3155) to the SAME
# capture bus -- a PRE-EXISTING, untouched-this-session tap of the SAME
# physical IO_sdram_dq[15:0] pins, on clk_sys, a completely independent
# register and clock domain from sd_data_q. If it shows the SAME bias toward
# 1 on the SAME 6 bit positions, that's real, hardware-level, independent
# confirmation -- not an artifact of this ticket's own new RTL.
#
# Prerequisite: the board must already be flashed, from the Mac, with the
# build this round produced (rtl/pcehero_nano_top.v: jcapture_d widened to
# 70 bits, g10_dq_l added). Run check_flashed_build.tcl first if unsure --
# expect capturewidth 71 (70 + RLE flag), capturedepth 10.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round2_g10crosscheck.tcl"
#
# What it does: same proven method as round 1 -- arm on sys_rst_n rising
# edge (the one trigger condition proven reliable on this board), then read
# back the next 1024 real clk_ram cycles via the proven, RLE-aware
# ::jcapture::fifo_to_csv. This round does NOT need address correlation --
# the question is a raw per-bit statistic on g10_dq_l, independent of which
# access (if any) is in flight -- so every sample is useful, not just the
# ones where latch2_port==PORT_ROM.

init
scan_chain

# Field order matches rtl/pcehero_nano_top.v's jcapture_d concatenation
# exactly, LSB (bit 0) first:
set capture_fields {
	{ sys_rst_n     1 }
	{ latch2_addr  19 }
	{ latch2_port   2 }
	{ sd_data_q    32 }
	{ g10_dq_l     16 }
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
	puts "TRIGGERED after ~${i}s. sys_rst_n DID rise. Collecting the FIFO to round2_g10crosscheck.csv"
	::jcapture::wait_busy
	set chan [open [file join $loc round2_g10crosscheck.csv] w]
	puts $chan "idx\tsys_rst_n\tlatch2_addr\tlatch2_port\tsd_data_q\tg10_dq_l"
	::jcapture::fifo_to_csv $chan
	puts "Done -- round2_g10crosscheck.csv written."
	puts "Next: offline, compute per-bit P(bit=1) across ALL rows for g10_dq_l[15:0]"
	puts "and compare bits 0/1/3/5/7/13 against the other 10 -- a strong bias on"
	puts "exactly those 6, independent of sd_data_q, confirms real hardware behaviour."
} else {
	puts "TIMED OUT after ${max_wait_s}s with no trigger -- sys_rst_n did not rise in that window."
	::jcapture::command abort
	puts "Capture aborted cleanly."
}
exit
