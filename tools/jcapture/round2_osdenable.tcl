# #32, 2026-09-23 round 2: does the OSD-enable command (F12) ever actually
# reach osd_u8g2.v's own `enabled`/`command` registers? Companion link
# confirmed alive (round1_companion.tcl), reset and sync polarity both
# confirmed correct against the real hardware-proven reference -- yet F12
# still shows nothing on screen. This narrows whether the remaining bug is
# upstream (SPI target routing never reaching the OSD channel at all) or
# downstream (enabled genuinely sets, but the picture doesn't show it).
#
# Usage, from this directory (press F12 a few times WHILE this runs):
#   openocd -f tangnano20k.cfg -c "source round2_osdenable.tcl"

init
scan_chain

set capture_fields {
	{ sys_rst_n        1 }
	{ pad1             1 }
	{ spi_ext          1 }
	{ ever_osd_strobe  1 }
	{ ever_osd_start   1 }
	{ ever_cmd1        1 }
	{ ever_cmd2        1 }
	{ enabled          1 }
	{ command          8 }
	{ pad_high        42 }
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

set n_samples 24
set interval_ms 500
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s total) -- press F12 a few times now..."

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
	puts "  sample $i: spi_ext=[lindex $vals 2] ever_osd_strobe=[lindex $vals 3] ever_osd_start=[lindex $vals 4] ever_cmd1=[lindex $vals 5] ever_cmd2=[lindex $vals 6] enabled=[lindex $vals 7] command=[lindex $vals 8]"
	after $interval_ms
}
exit
