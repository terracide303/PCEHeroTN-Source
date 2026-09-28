# #32, 2026-09-28: does joystick0_console[3] arrive on silicon with Start held?
# Replaces round32_pad.tcl's timed sequence (the time-correlated reading that
# was wrong about the D-pad) with ONE named state held for the WHOLE window,
# summarised as a count per distinct value -- no timing to correlate.
# Needs JCAPTURE=1 and JCAP_PAD=1 in rtl/pcehero_nano_top.v.
#
# Usage, from this directory, one run per state, button held BEFORE start:
#   openocd -f tangnano20k.cfg -c "set label start" -c "source round32b_held.tcl"
#
# Readings (console = joystick0_console):
#   nothing held -> console 0x00                         (baseline)
#   Select held  -> console 0x04                         (self-check: if not, the instrument is wrong)
#   Start held   -> 0x08: byte arrives, fault is past console[3] (pad_run/joypad.v)
#                   0x00: byte never arrives -> SPI/HID push path, back to @workshop

init
scan_chain

if {![info exists label]} { set label "unlabelled" }

set capture_fields {
	{ pll_locked        1 }
	{ joystick0         8 }
	{ joystick0_console 8 }
	{ unused           41 }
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

set n_samples 40
set interval_ms 200
puts "state=$label: ${n_samples} snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s)"

array set hist {}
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
	set key "pll=[lindex $vals 0] joystick0=0x[lindex $vals 1] joystick0_console=0x[lindex $vals 2]"
	if {[info exists hist($key)]} { incr hist($key) } else { set hist($key) 1 }
	after $interval_ms
}
puts "RESULT state=$label"
foreach k [lsort [array names hist]] { puts "  $hist($k)/$n_samples  $k" }
exit
