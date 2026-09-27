# #32, 2026-09-27: settle the D-pad orientation and Select/Run mapping by
# reading joystick0[7:0]/joystick0_console[7:0] directly, instead of chasing
# Dennis's verbal descriptions through another RTL guess -- two guesses in a
# row produced mutually-inconsistent reports (see docs/PLAN.md #32). No
# trigger involved (the trigger comparator is not trusted on this project,
# see round2_freerun.tcl's own header) -- untriggered jcapture_cmd_sample
# polling, same proven method.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round32_pad.tcl"
#
# Coordinate with Dennis on a fixed timed sequence BEFORE starting this
# script (each held ~3s with ~2s gaps, in order): Up, Down, Left, Right,
# Select, Run/Start. Start the script the moment he says "starting" -- the
# sample index x 250ms gives an approximate elapsed-time readout to
# correlate against, with generous slack built into the hold/gap timing.

init
scan_chain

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

set n_samples 140
set interval_ms 250
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s total)..."
puts "Sequence to press NOW, held ~3s each with ~2s gaps: Up, Down, Left, Right, Select, Run/Start"

set prev_joy ""
set prev_console ""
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
	set joy [lindex $vals 1]
	set console [lindex $vals 2]
	set t_ms [expr {$i*$interval_ms}]
	set mark ""
	if {$joy != $prev_joy || $console != $prev_console} { set mark "  <-- CHANGE" }
	puts "  t=[format %5d $t_ms]ms sample [format %3d $i]: joystick0=0x${joy} joystick0_console=0x${console}${mark}"
	set prev_joy $joy
	set prev_console $console
	after $interval_ms
}
puts "Done. Read joystick0's bits back against: bit0=?,1=?,2=?,3=? (Right/Left/Down/Up in some order), bit4/5=Fire1/Fire2. joystick0_console bit2=Select(back), bit3=Run(start) per hid.c."
exit
