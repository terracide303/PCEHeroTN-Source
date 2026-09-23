# #31 round 5: round 4 disproved video timing as the cause
# (video_vbl_toggle_seen=1, real, every sample). The open question is now
# squarely why the CPU never writes anywhere (any_wr_seen=0, round 3)
# despite visibly executing across multiple banks (bank_or=0x07). This round
# wires the EXISTING fetches counter (rtl/pcehero_nano_top.v ~line 3251,
# += 1 on every o_rom_a CHANGE -- real forward motion, not just activity)
# into the capture bus, RAW rather than sticky, and reads it as a time
# series across the same 30-sample/500ms poll every round has used: if the
# low 14 bits keep changing sample-to-sample across the whole ~15s, the CPU
# is still making forward progress the entire window (even a tight stall
# loop over a small address range still advances this every pass -- only a
# genuine halt, or a true 1-2-address spin, would plateau it).
#
# Usage, from this directory. Power up FRESH (full cycle, not reset) right
# BEFORE starting this, and do NOT touch F12 for at least the first ~10
# samples (5s).
#   openocd -f tangnano20k.cfg -c "source round5_fetchprogress.tcl"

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
	{ fetches_lo        14 }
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
	puts "  sample $i: any_fetch_seen=[lindex $vals 14] any_wr_seen=[lindex $vals 16] bank_or=0x[lindex $vals 26] ar_or=0x[lindex $vals 27] video_vbl_toggle_seen=[lindex $vals 28] fetches_lo=0x[lindex $vals 29]"
	after $interval_ms
}
exit
