# #31 round 23 -- real byte-content capture, cross-checked against Bonk's
# Adventure's own real ROM file (roms/Bonk's Adventure (U).pce), the same
# technique #130's DQ investigation used for R-Type. Answers whether
# pce_sdram_bank2.v is actually serving Bonk's correct bytes on real
# hardware, or whether the corruption Dennis saw ("some graphics and text
# look fine ... some look weird an glitchy") shows up as real, capturable
# wrong bytes -- settling round 22's own two live theories (a residual
# digital write-race vs. the already-known #121 IO_sdram_dq analog
# Setup-timing risk, which THIS technique can actually catch since it reads
# real silicon, not simulation).
#
# capture_fields is LSB-first, matching jcapture_d's own Verilog
# concatenation read right-to-left (rtl/pcehero_nano_top.v's own round-23
# jcapture_d, temporary debug build -- see that file's own comment there).
#
# Usage: with Bonk's Adventure already loaded and running (real hardware,
# JTAG-only from here -- no button presses needed once it's loaded):
#   openocd -f tangnano20k.cfg -c "source round23_bonkdq.tcl"
#
# Untriggered polling (same technique every #31/#130 round has used since
# #129's own trigger mechanism was found untrustworthy) -- takes many
# samples, most will show PORT_REFRESH or PORT_WRAM (bank 1, if WRAM_BRAM=0
# -- check before reading results) or PORT_NONE; only PORT_ROM(1) samples
# are useful here. Increase n_samples / decrease interval_ms for better
# odds of catching enough real ROM reads in one run.

init
scan_chain

set capture_fields {
	{ pll_locked        1 }
	{ write_recent      4 }
	{ latch2_port       2 }
	{ latch2_addr      19 }
	{ sd_data_q        32 }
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

set n_samples 40000
set interval_ms 0
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000.0}]s total)."
puts "Bonk's Adventure should already be loaded and running -- no action needed from Dennis during this window."
puts "addr,port,write_recent,data_hex"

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
	# field order in $vals matches capture_fields: 0=pll_locked
	# 1=write_recent 2=latch2_port 3=latch2_addr 4=sd_data_q
	set port    [lindex $vals 2]
	set addr    [lindex $vals 3]
	set wrec    [lindex $vals 1]
	set data    [lindex $vals 4]
	# vdrscan returns raw hex-digit strings, NOT Tcl integers (a leading
	# zero makes Tcl's own `format %x` misparse them as invalid octal) --
	# same reasoning round10_sdccrash.tcl's own header comment gives for
	# just concatenating these directly rather than reformatting them.
	if {$port == 1} {
		puts "0x$addr,ROM,0x$wrec,0x$data"
	}
	after $interval_ms
}
exit
