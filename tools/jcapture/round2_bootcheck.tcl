# #31 round 2: the black screen survived a config.xml fix, an SD-card-removed
# trial, AND a fresh independently-healthy-margin rebuild -- rung 2 (diffing
# against the last confirmed-working commit, a84a0b3) came back clean for
# BOTH suspect paths (rtl/rom_loader.v/pce_top_extram.vhd byte-identical;
# osd_u8g2.v/pce_scandoubler.v/pce_hdmi_di.v also byte-identical). Per this
# project's own established precedent for exactly this shape of problem
# (#32's own OSD arc), the next real step is a live capture, not a fourth
# RTL theory.
#
# Two questions in one round, reusing #14/#40's own existing clk_sys sticky
# debug latches (rtl/pcehero_nano_top.v ~line 3090 on) rather than adding
# new ones, plus one new boundary-only tap (dbg_osd_diff_seen, ~line 1934,
# right after osd_rgb -- NOT inside the vendored osd_u8g2.v):
#
#   (1) Is the CPU fetching/executing ROM at all on this regressed build?
#       any_fetch_seen / vec_addr_seen / vec_rdy_seen / vec_byte /
#       reset_vec_ok / above8k_seen / the four mism_* content checks /
#       ram_write_seen / vbl_seen / vdc_irq_seen / dbg_loading (live).
#   (2) Is the OSD compositor stuck drawing over the picture, independent
#       of anyone pressing F12? dbg_osd_diff_seen -- a boundary equality
#       check (osd_rgb != sd_rgb), exact by construction, not a guess.
#
# Sticky "ever_X" latches (all except dbg_loading/pll_locked, which are
# live), cleared only by pll_locked's own reset -- a 500ms poll can't miss a
# transient. Same technique round1_sdcbrowse.tcl and round3_spitarget.tcl
# already proved out for exactly this class of question.
#
# Usage, from this directory. Power up FRESH (full cycle, not reset) right
# BEFORE starting this, and do NOT touch F12 for at least the first ~10
# samples (5s) -- the whole point is reading the state before any OSD
# interaction, so an early press would contaminate the one variable this
# round is isolating.
#   openocd -f tangnano20k.cfg -c "source round2_bootcheck.tcl"

init
scan_chain

# NOTE: capture_fields is LSB-first (matches jcapture_d's own Verilog
# concatenation read right-to-left) -- round1_sdcbrowse.tcl's own sys_rst_n
# (that bus's bit[0]) listed first is the proof, not something to reassume.
# Got this backwards the first time through this round: with spare (a
# hardwired-zero region) listed FIRST instead of last, every subsequent
# field read from a shifted-wrong position and came back all-zero --
# tooling bug, not a real "PLL never locks" finding. Fixed here.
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
	{ spare             35 }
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
	puts "  sample $i: pll_locked=[lindex $vals 0] dbg_loading=[lindex $vals 1] vdc_irq_seen=[lindex $vals 2] vbl_seen=[lindex $vals 3] ram_write_seen=[lindex $vals 4] mism_20=[lindex $vals 5] mism_10=[lindex $vals 6] mism_1F=[lindex $vals 7] mism_00=[lindex $vals 8] above8k_seen=[lindex $vals 9] reset_vec_ok=[lindex $vals 10] vec_byte=[format 0x%02X [lindex $vals 11]] vec_rdy_seen=[lindex $vals 12] vec_addr_seen=[lindex $vals 13] any_fetch_seen=[lindex $vals 14] osd_diff_seen=[lindex $vals 15]"
	after $interval_ms
}
exit
