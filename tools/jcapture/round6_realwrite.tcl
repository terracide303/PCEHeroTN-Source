# #31 round 6: rung-1 code read (RESUME_HERE.md's own correction, same
# session) found that almost every "write-shaped" bit rounds 3-5 relied on
# (any_wr_seen, ar_or, ar_nonzero_seen, ar2_seen, cpuwr_pend_seen,
# vce_written, vdc_written, irq_vbl_s, ie_any_s, ram_sel_seen, plus
# vdc_irq_seen/vbl_seen from earlier rounds) reads a wire with ZERO drivers
# anywhere in rtl/pce_top_extram.vhd's real entity port list -- confirmed by
# reading the whole port list end to end, not assumed. Every one of those
# "dark" readings in rounds 3-5 proves nothing about real CPU write
# behaviour; the elaborate "CPU never completes its first STA" theory built
# on them in round 5 is therefore unconfirmed, not disproven.
#
# Real fix, no build shortcuts: added ONE new genuinely-driven port,
# DBG_CPU_WR (pce_top_extram.vhd, CPU_CE and not CPU_WR_N, same
# registered-snapshot style as the already-real DBG_VDC_WSTB family), wired
# to w_dbg_cpu_wr in pcehero_nano_top.v and captured here as
# any_wr_real_seen. Also wires in core_ran (existing sticky "was reset_n
# ever high" latch, ~line 2350, never captured before) -- distinguishes
# "held in reset the whole time" from "reset released, CPU genuinely
# stuck/looping".
#
# Both repurpose bit positions previously held by the now-confirmed-dead
# slot_cpu_seen/ie_any_s -- bus width UNCHANGED (58 bits), same
# capture_fields shape/order as round 5's script, only those two names
# changed.
#
# Usage, from this directory. Power up FRESH (full cycle, not reset) right
# BEFORE starting this, and do NOT touch F12 for at least the first ~10
# samples (5s).
#   openocd -f tangnano20k.cfg -c "source round6_realwrite.tcl"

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
	{ core_ran           1 }
	{ any_wr_real_seen   1 }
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
	puts "  sample $i: core_ran=[lindex $vals 24] any_wr_real_seen=[lindex $vals 25] any_fetch_seen=[lindex $vals 14] bank_or=0x[lindex $vals 26] fetches_lo=0x[lindex $vals 29] osd_diff_seen=[lindex $vals 15] video_vbl_toggle_seen=[lindex $vals 28] any_wr_seen(dead)=[lindex $vals 16]"
	after $interval_ms
}
exit
