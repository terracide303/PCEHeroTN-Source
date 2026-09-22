# #130 round 3: does the stuck-bit pattern correlate with a recent WRAM write?
#
# Round 1 (round1_dq130.tcl) found bits 0/1/3/5/7/13 of sd_data_q stuck at 1,
# 100% of the time, cross-checked against roms/game.pce. Round 2's intended
# cross-check (g10_dq_l) turned out to be dead in this build -- see
# rtl/pcehero_nano_top.v's #130 round-2 comment -- not a contradiction, just
# uninformative.
#
# This round tests a specific, nameable, FIXABLE hypothesis directly:
# rtl/pce_sdram_bank2.v has `writeblocked` (stalls a new WRITE while a
# recent READ is still draining) but nothing symmetric stalling a new READ
# right after a WRITE. WRAM_BRAM=0 this build makes real WRAM writes live
# on the same physical bus the captured ROM reads share. dbg_write_recent is
# a new 4-cycle shift-register history of cas_wr (a write issued at the CAS
# stage), captured alongside sd_data_q/latch2_port/latch2_addr on the SAME
# cycle.
#
# Prerequisite: the board must already be flashed, from the Mac, with the
# build this round produced. Run check_flashed_build.tcl first if unsure --
# expect capturewidth 59 (58 + RLE flag), capturedepth 10.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round3_writerecent.tcl"
#
# What it does: same proven method as rounds 1/2 -- arm on sys_rst_n rising
# edge, read back the next 1024 real clk_ram cycles via the proven, RLE-aware
# ::jcapture::fifo_to_csv.

init
scan_chain

# Field order matches rtl/pcehero_nano_top.v's jcapture_d concatenation
# exactly, LSB (bit 0) first:
set capture_fields {
	{ sys_rst_n     1 }
	{ latch2_addr  19 }
	{ latch2_port   2 }
	{ sd_data_q    32 }
	{ write_recent  4 }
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
	puts "TRIGGERED after ~${i}s. sys_rst_n DID rise. Collecting the FIFO to round3_writerecent.csv"
	::jcapture::wait_busy
	set chan [open [file join $loc round3_writerecent.csv] w]
	puts $chan "idx\tsys_rst_n\tlatch2_addr\tlatch2_port\tsd_data_q\twrite_recent"
	::jcapture::fifo_to_csv $chan
	puts "Done -- round3_writerecent.csv written."
	puts {Next: offline, filter latch2_port==0x1 (PORT_ROM) rows, cross-check}
	puts "sd_data_q against roms/game.pce as in round 1, and check whether the"
	puts "stuck-bit samples correlate with write_recent != 0 (a write within the"
	puts "last 4 cycles) more than the clean samples do."
} else {
	puts "TIMED OUT after ${max_wait_s}s with no trigger -- sys_rst_n did not rise in that window."
	::jcapture::command abort
	puts "Capture aborted cleanly."
}
exit
