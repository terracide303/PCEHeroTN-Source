# #31 round 27 -- does HuC6280 zero-page mode ($02/$03/$04/$06/$07, the
# operands round 24's own hang-loop disassembly found) really hit CPU work
# RAM, or the SAME logical/physical address as the routine's own STA
# $0002/STA $0003 (VDC data-port I/O)? Round 24 assumed RAM without
# checking; source/mister/HUC6280/HUC6280.vhd:150-151 decodes both RAM_SEL
# and VDC_SEL off the CPU's physical address post-MPR, and
# HUC6280_AG.vhd's own zero-page addressing mode never offsets away from
# page $00 -- so which one is real depends on what MPR0 physically holds,
# a hardware fact, not something rung 1/2 can settle further (see
# RESUME_HERE.md's round 27 entry for the full reasoning).
#
# This is a property of the CPU/MPR convention, not of Bonk's Adventure
# specifically -- runs against WHATEVER is currently on the board (the
# standing flash-boot ROM is fine), no SD load, no Dennis action needed.
#
# capture_fields is LSB-first, matching jcapture_d's own Verilog
# concatenation read right-to-left (rtl/pcehero_nano_top.v's round-27
# TEMPORARY jcapture_d -- reverted after this round, not committed as-is).
#
# Usage: openocd -f tangnano20k.cfg -c "source round27_zpcheck.tcl"

init
scan_chain

set capture_fields {
	{ pll_locked   1 }
	{ spare_lo     7 }
	{ rom_rd       1 }
	{ ext_ram_ce   1 }
	{ ext_ram_wr   1 }
	{ ext_ram_a   13 }
	{ ext_ram_do   8 }
	{ rom_a       22 }
	{ spare_hi     4 }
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
puts "Taking ${n_samples} untriggered snapshots, ${interval_ms}ms apart."
puts "No SD load / Dennis action needed -- runs against whatever's currently booted."
puts "rom_ce_hit,rom_a_hex,ext_ram_ce,ext_ram_wr,ext_ram_a_hex,ext_ram_do_hex,rom_rd"

set n_io_hit 0
set n_ram_hit 0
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
	# vals order matches capture_fields: 0=pll_locked 1=spare_lo 2=rom_rd
	# 3=ext_ram_ce 4=ext_ram_wr 5=ext_ram_a 6=ext_ram_do 7=rom_a 8=spare_hi
	set rom_rd    [lindex $vals 2]
	set ram_ce    [lindex $vals 3]
	set ram_wr    [lindex $vals 4]
	set ram_a     [lindex $vals 5]
	set ram_do    [lindex $vals 6]
	set roma      [lindex $vals 7]
	# vdrscan returns raw hex-digit strings (leading zeros make Tcl's own
	# %x misparse as octal) -- reuse round10/round23's own workaround:
	# leave rom_a's own page classification (RAM $F8-FB vs I/O $FF) to
	# offline analysis (round27_check_zp.py), which can do the real hex
	# arithmetic without Tcl's octal-parse footgun.
	set ram_a_dec 0
	catch {set ram_a_dec [expr 0x$ram_a]}
	set is_zp_addr [expr {$ram_a_dec == 2 || $ram_a_dec == 3 || $ram_a_dec == 4 || $ram_a_dec == 6 || $ram_a_dec == 7}]
	if {$ram_ce != 0 && $is_zp_addr} {
		incr n_ram_hit
		puts "RAMHIT,0x$roma,$ram_ce,$ram_wr,0x$ram_a,0x$ram_do,$rom_rd"
	}
	if {!$rom_rd} {
		# a non-ROM cycle; log the address so we can grep for the $FF
		# (I/O) page's own zero-page-region hits offline too, since
		# ext_ram_ce only fires for the RAM page -- an I/O-page access
		# to logical $0002 shows up here as rom_a in $1FE000-$1FFFFF,
		# not as ext_ram_ce.
		puts "NONROM,0x$roma,$ram_ce,$ram_wr,0x$ram_a,0x$ram_do,$rom_rd"
	}
	after $interval_ms
}
puts "DONE: ${n_samples} samples taken -- offline analysis reads the CSV-shaped stdout above."
exit
