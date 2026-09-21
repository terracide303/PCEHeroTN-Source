# #129 round 2, diagnostic bypass: does EXT_RAM_SEL/EXT_RAM_CE ever go high,
# checked WITHOUT relying on jcapture's trigger comparator at all.
#
# Every arm/trigger attempt against this signal (posedge, value-match, with
# and without lead-in, before and after a power-cycle) has reported an
# instant match contradicted by the dumped waveform (ce reads flat 0
# throughout every time). Rather than keep guessing at the trigger
# mechanism, this script sidesteps it: `jcapture_cmd_sample` takes one
# immediate, untriggered snapshot of the live capture bus on command, no
# arming/matching logic involved at all. Repeating that every ~0.5s over a
# real window and reading each snapshot back directly settles the actual
# question (does ce ever read 1) independent of whatever's wrong with the
# trigger path.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round2_freerun.tcl"

init
scan_chain

set capture_fields {
	{ g_resetn    1 }
	{ ext_ram_ce  1 }
	{ ext_ram_wr  1 }
	{ wram_addr  13 }
	{ ext_ram_do  8 }
	{ wram_dout   8 }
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
set ever_high 0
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
	# vals order matches capture_fields (LSB-first) plus the trailing RLE bit;
	# index 1 is ext_ram_ce.
	set ce [lindex $vals 1]
	set resetn [lindex $vals 0]
	puts "  sample $i: g_resetn=$resetn ext_ram_ce=$ce"
	if {$ce != 0} {
		set ever_high 1
		puts "  *** ext_ram_ce read non-zero at sample $i ***"
	}
	after $interval_ms
}

if {$ever_high} {
	puts "RESULT: ext_ram_ce WAS observed non-zero at least once across ${n_samples} untriggered samples."
} else {
	puts "RESULT: ext_ram_ce read 0 in EVERY one of ${n_samples} untriggered samples over ~[expr {$n_samples*$interval_ms/1000}]s."
	puts "This does not depend on the trigger mechanism at all -- a direct poll."
}
exit
