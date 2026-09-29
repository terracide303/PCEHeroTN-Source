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
//   JOY_OUT[0] is SEL: 0 selects the four face/system buttons (Run, Select,
//   II, I), 1 selects the D-pad (Left, Right, Down, Up).
//   The upper nibble the CPU actually reads is a fixed device-presence tag
//   (no CD-ROM unit, TurboGrafx-16), not pad data -- rtl/pce_top_extram.vhd
//   already drives that ("not CD_EN & "011""), so this module owns only the
//   low nibble it's given the JOY_IN port for.
//
// #153 -- multitap (TurboTap), so a second pad reaches the game. Ported
// from MiSTer TurboGrafx16_MiSTer/TurboGrafx16.sv (master, fetched
// 2026-09-29), input_block ~l.915-980 and joy_data ~l.852-866:
//
//   if (joy_out[1]) begin joy_port <= 0; joy_latch <= 0; end
//   else if (joy_out[0] && ~last_gp[0] && status[2]) joy_port <= joy_port + 1;
//   joy_latch <= joy_data[{high_buttons, joy_out[0], 2'b00} +:4];
//   joy_data = port 0..4 ? ~{..., buttons, dpad} : 16'h0FFF;
//
// i.e. CLR (JOY_OUT[1]) high resets the tap to port 0 and reads 0000;
// each SEL rising edge with CLR low steps to the next port. Port 0 = P1,
// port 1 = P2, ports 2..7 read all-released (MiSTer's default 16'h0FFF --
// an empty tap socket, pulled up). The CLR->0000 read is also what a lone
// real pad returns (its '157 is disabled by CLR), so it applies with or
// without the tap. Left out of the port: 6-button high_buttons, turbo
// joyrept, mouse/XE-1AP/pachinko/SNAC -- none has an input device here.
// MULTITAP=0 keeps the port pinned at 0 (MiSTer with status[2]=0).
//
// Real PCE pad lines are open-collector, pulled up: a pressed button reads
// as 0. This module's pad inputs are active-HIGH ("pressed"=1), so the one
// inversion to the real wire protocol happens here, once.
//
// pN = {run, select, ii, i, left, down, right, up}: the high nibble is what
// SEL=0 returns, the low nibble what SEL=1 returns.
// #32, 2026-09-28: D-pad order is Up=bit0, Right=bit1, Down=bit2, Left=bit3,
// per the CD-ROM2 BIOS Manual's EX_JOYSNS byte (docs/datasheets/text: bit4
// UP, 5 RIGHT, 6 DOWN, 7 LEFT). Torlus's "P1_LEFT & P1_RIGHT & P1_DOWN &
// P1_UP" has Right and Down the other way round, and this file had copied
// it (symptom on both the DB9 stick and the USB pad: "Right goes DOWN").
//
`default_nettype none

module joypad #(
    parameter MULTITAP = 1
) (
    input  wire        clk,          // clk_sys, the domain JOY_OUT comes from
    input  wire        joy_out_sel,  // JOY_OUT[0] from pce_top_extram
    input  wire        joy_out_clr,  // JOY_OUT[1] from pce_top_extram

    input  wire [7:0]  p1,           // {run, select, ii, i, left, down, right, up}
    input  wire [7:0]  p2,

    output reg  [3:0]  joy_in = 4'hF // to pce_top_extram's JOY_IN
);

reg [2:0] joy_port = 3'd0;
reg       last_sel = 1'b0;

wire [7:0] port_data = (joy_port == 3'd0) ? ~p1 :
                       (joy_port == 3'd1) ? ~p2 : 8'hFF;

always @(posedge clk) begin
    last_sel <= joy_out_sel;
    joy_in   <= joy_out_sel ? port_data[3:0] : port_data[7:4];

    if (joy_out_clr) begin
        joy_port <= 3'd0;
        joy_in   <= 4'h0;
    end else if (MULTITAP && joy_out_sel && !last_sel)
        joy_port <= joy_port + 3'd1;
end

endmodule

`default_nettype wire
