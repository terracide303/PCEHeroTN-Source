# Quick, read-only check: what bitstream is actually flashed right now?
# jcapture reports its own capturewidth/capturedepth/triggerwidth/designid
# over JTAG regardless of what capture_fields a script assumes -- this reads
# those raw, with NO assumption about the bus layout, so it's safe to run
# against whatever's currently on the board.
#
# Usage: openocd -f tangnano20k.cfg -c "source check_flashed_build.tcl"

init
scan_chain

set ::jcapture::devices {
	{ 0x0000081b 0x42 0x43 GW2AR }
}
set ::jcapture::irsize 5
set id [jtag cget target.tap -idcode]
puts "IDCODE: $id"

set ::jcapture::vir 0x42
set ::jcapture::vdr 0x43
set ::jcapture::tap target.tap

proc virscan {{cmd status}} {
	set codes {"cmd" "read" "write" "setleadin" "setmask" "setinvert" "setedge" "capturewidth" "capturedepth" "triggerwidth" "subsample" "status"}
	set v [lsearch $codes $cmd]
	irscan $::jcapture::tap $::jcapture::vir
	return [drscan $::jcapture::tap $::jcapture::irsize $v]
}
proc vdrscan {c v} {
	irscan $::jcapture::tap $::jcapture::vdr
	return [drscan $::jcapture::tap $c $v]
}

virscan capturewidth
puts "capturewidth (jtag_drsize): [vdrscan 32 0]"
virscan capturedepth
puts "capturedepth (log2):        [vdrscan 32 0]"
virscan triggerwidth
puts "triggerwidth:                [vdrscan 32 0]"
virscan status
set st [vdrscan 28 0]
puts "status (raw):                $st"
scan $st %x stv
set designid [expr {($stv >> 4) & 0xffff}]
puts "designid: 0x[format %x $designid] (expect 0x35ac if this is a jcapture build at all)"
exit
