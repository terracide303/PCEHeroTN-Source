# #32, 2026-09-23: does the FPGA ever see ANY real activity on the companion
# SPI/m0s pins at all? Dennis's real hardware shows zero response on both HID
# (Stadia controller, then a plain USB keyboard) and OSD (F12), with a fresh,
# confirmed-correct Pico firmware (MiSTle-Dev/FPGA-Companion v1.4.27) already
# ruling out "wrong firmware". This checks the electrical layer directly
# instead of guessing further RTL changes -- untriggered polling (this
# project's own round2_freerun.tcl precedent), because jcapture's trigger
# mechanism has an unrelated, already-documented history of unreliability
# here (#129).
#
# Sticky "ever seen 0 / ever seen 1" bits per pin (set in RTL, see
# rtl/pcehero_nano_top.v's own #32 jcapture_d comment) rather than raw
# instantaneous levels alone -- a signal that's genuinely toggling can still
# read as constant in slow, sparsely-spaced untriggered samples; a one-way
# latch accumulates real evidence across the whole window instead.
#
# Usage, from this directory:
#   openocd -f tangnano20k.cfg -c "source round1_companion.tcl"

init
scan_chain

set capture_fields {
	{ sys_rst_n        1 }
	{ pad_low5         5 }
	{ spi_irqn         1 }
	{ spi_dat          1 }
	{ spi_csn          1 }
	{ spi_sclk         1 }
	{ m0s              5 }
	{ spi_ext          1 }
	{ spi_irqn_ever0   1 }
	{ spi_irqn_ever1   1 }
	{ spi_dat_ever0    1 }
	{ spi_dat_ever1    1 }
	{ spi_csn_ever0    1 }
	{ spi_csn_ever1    1 }
	{ spi_sclk_ever0   1 }
	{ spi_sclk_ever1   1 }
	{ m0s_ever0        5 }
	{ m0s_ever1        5 }
	{ pad_high24      24 }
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

set n_samples 6
set interval_ms 500
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s total)..."

set field_names [list sys_rst_n pad_low5 spi_irqn spi_dat spi_csn spi_sclk m0s spi_ext spi_irqn_ever0 spi_irqn_ever1 spi_dat_ever0 spi_dat_ever1 spi_csn_ever0 spi_csn_ever1 spi_sclk_ever0 spi_sclk_ever1 m0s_ever0 m0s_ever1 pad_high24 jcapture_rle]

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
	if {$i == [expr {$n_samples - 1}]} {
		puts "  final sample ($i):"
		for {set j 0} {$j < $nfields} {incr j} {
			puts "    [lindex $field_names $j] = [lindex $vals $j]"
		}
	} else {
		puts "  sample $i: spi_ext=[lindex $vals 7] m0s=[lindex $vals 6] spi_sclk=[lindex $vals 5] spi_csn=[lindex $vals 4] spi_dat=[lindex $vals 3] spi_irqn=[lindex $vals 2]"
	}
	after $interval_ms
}
exit
