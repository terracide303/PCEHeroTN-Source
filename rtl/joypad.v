//
// joypad.v
//
// #32 -- the PC Engine joypad I/O-port protocol, as read through the
// HuC6280's own K/O port pins (rtl/pce_top_extram.vhd's JOY_OUT[1:0] /
// JOY_IN[3:0]). Diffed against two working originals before writing this,
// not derived from our own RTL:
//
//   source/src/pc_engine/pce_top.vhd (Torlus, DE0-Nano, hardware-proven --
//   CPU_IO_DI(3 downto 0) <= P1_RUN&P1_SELECT&P1_II&P1_I when SEL=0, else
//   P1_LEFT&P1_RIGHT&P1_DOWN&P1_UP when SEL=1)
//
//   rtl/pce_top_extram.vhd (MiSTer lineage, already vendored and used by
//   build_nano.tcl -- JOY_OUT <= CPU_IO_DO(1 downto 0);
//   K <= not CD_EN & "011" & JOY_IN)
//
// Both agree on the same shape, so this is a port of proven behaviour, not
// new protocol design:
//
//   JOY_OUT[0] is SEL: 0 selects the four face/system buttons (Run, Select,
//   II, I), 1 selects the D-pad (Left, Right, Down, Up).
//   JOY_OUT[1] is CLR, for multitap sequencing -- unused here, same as both
//   references, since this is a single non-multitap pad.
//   The upper nibble the CPU actually reads is a fixed device-presence tag
//   (no CD-ROM unit, TurboGrafx-16), not pad data -- rtl/pce_top_extram.vhd
//   already drives that ("not CD_EN & "011""), so this module owns only the
//   low nibble it's given the JOY_IN port for.
//
// Real PCE pad lines are open-collector, pulled up: a pressed button reads
// as 0. Torlus's own P1_SELECT <= KEY(3) (the DE0-Nano's own active-low
// button, fed straight into CPU_IO_DI with no inversion in between) confirms
// the CPU expects that polarity directly, not inverted again somewhere else.
// This module's pad_* inputs are active-HIGH ("pressed"=1) instead, so
// whatever drives them (USB HID pad, onboard button, ...) stays ordinary
// active-high logic -- the one inversion to the real wire protocol happens
// here, once.
//
`default_nettype none

module joypad (
    input  wire       joy_out_sel,  // JOY_OUT[0] from pce_top_extram

    input  wire        pad_up,
    input  wire        pad_down,
    input  wire        pad_left,
    input  wire        pad_right,
    input  wire        pad_i,
    input  wire        pad_ii,
    input  wire        pad_select,
    input  wire        pad_run,

    output wire [3:0]  joy_in        // to pce_top_extram's JOY_IN
);

wire [3:0] buttons_nibble = {pad_run, pad_select, pad_ii, pad_i};
wire [3:0] dpad_nibble    = {pad_left, pad_right, pad_down, pad_up};

assign joy_in = ~(joy_out_sel ? dpad_nibble : buttons_nibble);

endmodule

`default_nettype wire
