# #31 round 10 -- real hardware report: the OSD crashes on selecting a
# game and never comes back, even ~7s later (well past both the ~6ms
# interrupt delay this round added and the firmware's own 1s CORE_RW
# busy-poll timeout) -- a permanent fault, not a transient hang the
# firmware recovers from. SD card confirmed physically present for this
# trial (rules out "no card, guaranteed timeout" as the whole story).
#
# Four NEW sticky bits, repurposing the confirmed-dead irq_vbl_s/
# vdc_written/vce_written/cpuwr_pend_seen positions (same technique round
# 6 already used for slot_cpu_seen/ie_any_s) -- answers exactly how far
# the real handshake got before whatever crashes it:
#   sdc_core_rw_want_ever_seen   the sequencer started (inserted_pulse
#                                 decoded, S_RW_REQ entered) at all
#   sdc_core_rw_irq_ever_seen    the (genuinely delayed, round 10) SDC
#                                 interrupt line ever actually asserted
#   sdc_core_rw_reply_ever_seen  a CORE_RW reply ever came back from the
#                                 MCU (inferred from core_rw_want's own
#                                 falling edge, the exact event that
#                                 transition means inside
#                                 rtl/rom_sdc_loader.v's own S_RW_REQ)
#   sdc_load_done_ever_seen      the whole transfer structurally
#                                 completed (even though
#                                 ISOLATE_SD_FROM_ROM_BUS means no byte
#                                 could actually reach SDRAM)
#
# Bus width UNCHANGED (58 bits), same capture_fields shape/order as round
# 6's own script, only those four names changed.
#
# Usage: power up fresh, let the game run a few seconds untouched, THEN
# do the real trial (F12 -> select a game -> Enter) DURING this script's
# own 30-sample/15s polling window so at least some samples land after
# the crash. Re-run again afterward if the crash happens near the end of
# the window and you want more post-crash samples.
#   openocd -f tangnano20k.cfg -c "source round10_sdccrash.tcl"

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
	{ sdc_load_done_ever_seen    1 }
	{ sdc_core_rw_reply_ever_seen 1 }
	{ sdc_core_rw_irq_ever_seen   1 }
	{ sdc_core_rw_want_ever_seen  1 }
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
puts "Do the real trial (F12 -> select a game -> Enter) DURING this window."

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
	# NOTE: fixed a real labeling bug here after the fact -- capture_fields
	# above is LSB-first (index 20=load_done_ever_seen, 21=reply_ever_seen,
	# 22=irq_ever_seen, 23=want_ever_seen), but the first print of this
	# script had those four names in the OPPOSITE order, silently
	# misreporting a real, consistent (want=1,irq=1,reply=0,load_done=0)
	# result as (want=0,irq=0,reply=1,load_done=1) instead. Caught only by
	# noticing the original printed combination was logically impossible
	# (reply requires want to have been seen first) -- named here so a
	# future re-run of this exact file doesn't repeat the same misread.
	puts "  sample $i: want_ever=[lindex $vals 23] irq_ever=[lindex $vals 22] reply_ever=[lindex $vals 21] load_done_ever=[lindex $vals 20] core_ran=[lindex $vals 24] any_wr_real_seen=[lindex $vals 25] bank_or=0x[lindex $vals 26] fetches_lo=0x[lindex $vals 29] osd_diff_seen=[lindex $vals 15] video_vbl_toggle_seen=[lindex $vals 28]"
	after $interval_ms
}
exit
