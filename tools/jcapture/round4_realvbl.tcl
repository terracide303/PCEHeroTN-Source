# #31 round 4: a code read (RESUME_HERE.md's "CORRECTION" entry, same day)
# found vbl_seen's source, o_vdisp, has had ZERO drivers anywhere in rtl/
# since the 2026-09-01 VDC diagnostic-port removal -- it has never been real
# evidence about VBlank, on any build, not just this ticket's regression.
# This round replaces it with a REAL tap: video_vbl_toggle_seen, built on
# o_video_vbl (the actual VIDEO_VBL port, proven working elsewhere in this
# file's own older comments: "it is what draws the border"). Does the real
# vblank signal ever change at all (either edge) during the capture window.
#
# Keeps every other round-2/round-3 field for continuity/comparison. Same
# sticky "ever_X" technique, cleared only by reset.
#
# Usage, from this directory. Power up FRESH (full cycle, not reset) right
# BEFORE starting this, and do NOT touch F12 for at least the first ~10
# samples (5s).
#   openocd -f tangnano20k.cfg -c "source round4_realvbl.tcl"

init
scan_chain

# capture_fields is LSB-first, matching jcapture_d's own Verilog
# concatenation read right-to-left.
set capture_fields {
	{ pll_locked         1 }
	{ dbg_loading        1 }
	{ vdc_irq_seen       1 }
	{ vbl_seen           1 }
	{ ram_write_seen     1 }
	{ mism_20            1 }
	{ mism_10            1 }
	{ mism_1F            1 }
	{ mism_00            1 }
	{ above8k_seen       1 }
	{ reset_vec_ok       1 }
	{ vec_byte           8 }
	{ vec_rdy_seen       1 }
	{ vec_addr_seen      1 }
	{ any_fetch_seen     1 }
	{ osd_diff_seen      1 }
	{ any_wr_seen        1 }
	{ ram_sel_seen       1 }
	{ ar_nonzero_seen    1 }
	{ ar2_seen           1 }
	{ cpuwr_pend_seen    1 }
	{ vce_written        1 }
	{ vdc_written        1 }
	{ irq_vbl_s          1 }
	{ slot_cpu_seen      1 }
	{ ie_any_s           1 }
	{ bank_or            5 }
	{ ar_or              5 }
	{ video_vbl_toggle_seen 1 }
	{ spare             14 }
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

set n_samples 30
set interval_ms 500
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s total)."
puts "Power up FRESH now if you haven't already -- do NOT touch F12 for the first ~10 samples."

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
	puts "  sample $i: pll_locked=[lindex $vals 0] dbg_loading=[lindex $vals 1] vdc_irq_seen=[lindex $vals 2] vbl_seen=[lindex $vals 3] ram_write_seen=[lindex $vals 4] any_fetch_seen=[lindex $vals 14] any_wr_seen=[lindex $vals 16] slot_cpu_seen=[lindex $vals 24] video_vbl_toggle_seen=[lindex $vals 28]"
	after $interval_ms
}
exit
