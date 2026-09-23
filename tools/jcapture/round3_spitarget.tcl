# #32, 2026-09-23 round 3: which SPI target (0=sys,1=hid,2=osd,3=sdc) does
# the Pico actually select during a real transaction? Round 2 confirmed the
# OSD channel never receives a single command even with real F12 presses
# during the capture window. Real bus activity is already proven (round 1).
# This checks mcu_spi_new.v's own target-selection register directly.
#
# Usage, from this directory (press F12 a few times WHILE this runs):
#   openocd -f tangnano20k.cfg -c "source round3_spitarget.tcl"

init
scan_chain

set capture_fields {
	{ sys_rst_n        1 }
	{ pad1             1 }
	{ spi_ext          1 }
	{ pad9             9 }
	{ ever_sys         1 }
	{ ever_hid         1 }
	{ ever_osd         1 }
	{ ever_sdc         1 }
	{ spi_in_cnt       4 }
	{ spi_target       8 }
	{ spi_data_in      8 }
	{ pad_high        22 }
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
	puts "  sample $i: spi_ext=[lindex $vals 2] ever_sys=[lindex $vals 4] ever_hid=[lindex $vals 5] ever_osd=[lindex $vals 6] ever_sdc=[lindex $vals 7] spi_in_cnt=[lindex $vals 8] spi_target=[lindex $vals 9] spi_data_in=[lindex $vals 10]"
	after $interval_ms
}
exit
