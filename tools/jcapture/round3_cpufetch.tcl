# #129 round 3: is the CPU fetching ANYTHING at all post-reset?
#
# Round 2's untriggered poll (round2_freerun.tcl) found EXT_RAM_SEL never
# asserting over 30 real seconds, against a bus that no longer exists on
# this build -- the capture bus was rewired for this question instead (see
# rtl/pcehero_nano_top.v's #129 comment). This checks the more basic
# question behind that finding: does the CPU actually execute anything
# after reset releases, or is it stuck before ever fetching?
#
# Prerequisite: the board must be flashed with this build's bitstream (see
# RESUME_HERE.md/docs/PLAN.md #129 for the current commit/checksum).
#
# Trigger-gated capture (::jcapture::capture/settrigger) is NOT trusted on
# this board -- it produced an unexplained contradiction on the previous
# capture bus (instant "triggered" reports regardless of the actual signal,
# across several configurations and a power-cycle). This script uses the
# same untriggered jcapture_cmd_sample polling pattern that sidestepped it
# cleanly in round2_freerun.tcl instead.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round3_cpufetch.tcl"

init
scan_chain

# Field order matches rtl/pcehero_nano_top.v's jcapture_d concatenation
# exactly, LSB (bit 0) first:
set capture_fields {
	{ o_rom_rd     1 }
	{ rom_rdy      1 }
	{ wram_cpu_ce  1 }
	{ o_rom_a     22 }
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

set n_samples 60
set interval_ms 500
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s total)..."
set ever_rd 0
set ever_rdy0 0
set ever_ce 0
set last_addr {}
set addr_changed 0
for {set i 0} {$i < $n_samples} {incr i} {
	::jcapture::flush_fifo
	::jcapture::command sample
	set fields $::jcapture::fields
	set nfields [llength $fields]
	set lastfield [expr {$nfields - 1}]
	::jcapture::virscan read
	set vals ""
	for {set j 0} {$j < $nfields} {incr j} {
		set w [lindex [lindex $fields $j] 1]
		if {$j==0} {
			set d [::jcapture::vdrscan $w 0 -start]
		} elseif {$j==$lastfield} {
			set d [::jcapture::vdrscan $w 0 -end]
		} else {
			set d [::jcapture::vdrscan $w 0 -cont]
		}
		lappend vals $d
	}
	set rom_rd    [lindex $vals 0]
	set rom_rdy   [lindex $vals 1]
	set cpu_ce    [lindex $vals 2]
	set rom_a     [lindex $vals 3]
	puts "  sample $i: o_rom_rd=$rom_rd rom_rdy=$rom_rdy wram_cpu_ce=$cpu_ce o_rom_a=$rom_a"
	if {$rom_rd != 0} { set ever_rd 1 }
	if {$rom_rdy == 0} { set ever_rdy0 1 }
	if {$cpu_ce != 0} { set ever_ce 1 }
	if {$last_addr != "" && $rom_a != $last_addr} { set addr_changed 1 }
	set last_addr $rom_a
	after $interval_ms
}

puts ""
puts "RESULT over ${n_samples} untriggered samples (~[expr {$n_samples*$interval_ms/1000}]s):"
puts "  o_rom_rd ever non-zero:    $ever_rd"
puts "  rom_rdy ever seen LOW:     $ever_rdy0  (0 means WAIT_N never asserted -- CPU never stalled on a fetch either)"
puts "  wram_cpu_ce ever non-zero: $ever_ce"
puts "  o_rom_a ever changed:      $addr_changed"
exit
