# #31 round 1: real hardware still shows "no disk" after the MCU-read fix
# (source/fpga_companion/sdc_mcu_read.v, rtl/rom_sdc_loader.v's own
# arbiter) was flashed -- sim passed, real hardware didn't. Same discipline
# as #32's own three rounds: real evidence before another guess.
#
# Load-bearing question first: does the companion send SDC target-3
# MCU-initiated commands (STATUS/MCU_READ) AT ALL, and does the FPGA's own
# SD engine show any real electrical activity in response? Sticky "ever_X"
# latches, cleared only by sys_rst_n, so a 500ms poll can't miss a
# transient SD transaction -- same technique round3_spitarget.tcl already
# proved out for exactly this class of question.
#
# Usage, from this directory (press F12 -> Game a few times WHILE this
# runs, try actually opening the file browser):
#   openocd -f tangnano20k.cfg -c "source round1_sdcbrowse.tcl"

init
scan_chain

set capture_fields {
	{ sys_rst_n          1 }
	{ spare             20 }
	{ live_status_resp    8 }
	{ status_cmd_count    4 }
	{ mcu_read_ready_tgl  1 }
	{ mcu_read_req_tgl    1 }
	{ mcu_read_pending    1 }
	{ engine_state        3 }
	{ card_type           2 }
	{ sdcmd_stat          5 }
	{ ever_sd_dat0_low    1 }
	{ ever_sd_cmd_low     1 }
	{ ever_sd_sclk_high   1 }
	{ last_sdc_cmd        8 }
	{ ever_sdc_strobe     1 }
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
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart (~[expr {$n_samples*$interval_ms/1000}]s total) -- press F12 -> Game now, try browsing..."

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
	puts "  sample $i: ever_sdc_strobe=[lindex $vals 14] last_sdc_cmd=[lindex $vals 13] ever_sd_sclk_high=[lindex $vals 12] ever_sd_cmd_low=[lindex $vals 11] ever_sd_dat0_low=[lindex $vals 10] sdcmd_stat=[lindex $vals 9] card_type=[lindex $vals 8] engine_state=[lindex $vals 7] mcu_read_pending=[lindex $vals 6] req_tgl=[lindex $vals 5] ready_tgl=[lindex $vals 4] status_cmd_count=[lindex $vals 3] live_status_resp=[lindex $vals 2]"
	after $interval_ms
}
exit
