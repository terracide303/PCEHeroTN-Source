# #31 round 3: round 2 (round2_bootcheck.tcl) proved the CPU fetches and
# executes ROM correctly on this regressed build (any_fetch_seen/vec_*/
# reset_vec_ok/above8k_seen all lit, no mism_* content fault) but left two
# real, separately-latched dark bits unexplained: vbl_seen (VBlank never
# completes) and ram_write_seen (the CPU never writes work RAM). Those two
# symptoms could come from very different real causes -- the CPU stalled
# upstream of ANY write at all, vs. the CPU genuinely programming the VDC
# without ever reaching work RAM specifically while VDC's own vblank
# generation fails for an unrelated reason -- and round 2 could not tell
# them apart.
#
# ZERO new instrumentation this round -- every field below is an EXISTING
# sticky latch (rtl/pcehero_nano_top.v ~line 3135 on, #14/#40 vintage) that
# was simply never wired into a capture bus before. See that file's own
# #31-round-3 comment (~line 3631) for what each bit means and the
# dead-wire caution (round 4's own history once found o_vdc_wr/o_vce_wr/
# o_irq_vbl with zero real drivers -- a dark vdc_written/vce_written/
# irq_vbl_s reading here is not automatically "the CPU didn't do it").
#
# Same technique as round2_bootcheck.tcl: sticky "ever_X" latches (all
# except pll_locked, which is live), cleared only by reset -- a 500ms poll
# can't miss a transient.
#
# Usage, from this directory. Power up FRESH (full cycle, not reset) right
# BEFORE starting this, and do NOT touch F12 for at least the first ~10
# samples (5s) -- same isolation discipline as round 2.
#   openocd -f tangnano20k.cfg -c "source round3_vdcprobe.tcl"

init
scan_chain

# capture_fields is LSB-first, matching jcapture_d's own Verilog
# concatenation read right-to-left (round1_sdcbrowse.tcl / round2_bootcheck.tcl
# both already proved this out the hard way -- do not reassume MSB-first).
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
	{ spare             15 }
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
	puts "  sample $i: pll_locked=[lindex $vals 0] dbg_loading=[lindex $vals 1] vdc_irq_seen=[lindex $vals 2] vbl_seen=[lindex $vals 3] ram_write_seen=[lindex $vals 4] mism_20=[lindex $vals 5] mism_10=[lindex $vals 6] mism_1F=[lindex $vals 7] mism_00=[lindex $vals 8] above8k_seen=[lindex $vals 9] reset_vec_ok=[lindex $vals 10] vec_byte=[format 0x%02X [lindex $vals 11]] vec_rdy_seen=[lindex $vals 12] vec_addr_seen=[lindex $vals 13] any_fetch_seen=[lindex $vals 14] osd_diff_seen=[lindex $vals 15] any_wr_seen=[lindex $vals 16] ram_sel_seen=[lindex $vals 17] ar_nonzero_seen=[lindex $vals 18] ar2_seen=[lindex $vals 19] cpuwr_pend_seen=[lindex $vals 20] vce_written=[lindex $vals 21] vdc_written=[lindex $vals 22] irq_vbl_s=[lindex $vals 23] slot_cpu_seen=[lindex $vals 24] ie_any_s=[lindex $vals 25] bank_or=[format 0x%02X [lindex $vals 26]] ar_or=[format 0x%02X [lindex $vals 27]]"
	after $interval_ms
}
exit
