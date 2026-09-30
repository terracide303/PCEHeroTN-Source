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
// without the tap. Left out of the port: 6-button high_buttons,
// mouse/XE-1AP/pachinko/SNAC -- none has an input device here.
// MULTITAP=0 keeps the port pinned at 0 (MiSTer with status[2]=0).
//
// Real PCE pad lines are open-collector, pulled up: a pressed button reads
// as 0. This module's pad inputs are active-HIGH ("pressed"=1), so the one
// inversion to the real wire protocol happens here, once.
//
// #159 -- turbo ("2 Turbo" in MiSTer's Controller option, status[30:29]
// == 2'b01). Ported from the same TurboGrafx16.sv input_block (~l.933-947)
// and joy_data (~l.858):
//
//   if(~last_gp[1] & joy_out[1]) begin          // CLR rising = one scan
//     scan_counter <= scan_counter + 1'd1;
//     joyrept_0[0] <= (joy_0[8] & scan_counter[2]) | (joy_0[10] & scan_counter[1]) | joy_0[4];
//     joyrept_0[1] <= (joy_0[9] & scan_counter[2]) | (joy_0[11] & scan_counter[1]) | joy_0[5];
//   ...  joy_data = ~{..., turbo ? joyrept_0[1:0] : joy_0[5:4]};
//
// i.e. III / IV are turbo-I / turbo-II toggling every 4 pad scans, V / VI
// the same every 2 scans; plain I / II still press through. The rate is
// counted in the game's own pad scans (one per CLR edge), not in time --
// a game polling once a frame gets 7.5 Hz (III/IV) and 15 Hz (V/VI) at
// 60 Hz. In turbo mode I/II are sampled at the CLR edge, as MiSTer does.
// Turbo off leaves the P1/P2 bytes exactly as before #159.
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
    input  wire [3:0]  p1_turbo,     // #159: {VI, V, IV, III}, active-high
    input  wire [3:0]  p2_turbo,
    input  wire        turbo_en,     // #159: OSD Controller = 2 Turbo

    output reg  [3:0]  joy_in = 4'hF // to pce_top_extram's JOY_IN
);

reg [2:0] joy_port = 3'd0;
reg       last_sel = 1'b0;
reg       last_clr = 1'b0;
reg [3:0] scan_counter = 4'd0;
reg [1:0] rept1 = 2'b00, rept2 = 2'b00;   // #159: {ii, i} with turbo applied

wire [7:0] p1_eff = turbo_en ? {p1[7:6], rept1, p1[3:0]} : p1;
wire [7:0] p2_eff = turbo_en ? {p2[7:6], rept2, p2[3:0]} : p2;

wire [7:0] port_data = (joy_port == 3'd0) ? ~p1_eff :
                       (joy_port == 3'd1) ? ~p2_eff : 8'hFF;

always @(posedge clk) begin
    last_sel <= joy_out_sel;
    last_clr <= joy_out_clr;

    if (joy_out_clr && !last_clr) begin
        scan_counter <= scan_counter + 4'd1;
        rept1[0] <= (p1_turbo[0] & scan_counter[2]) | (p1_turbo[2] & scan_counter[1]) | p1[4];
        rept1[1] <= (p1_turbo[1] & scan_counter[2]) | (p1_turbo[3] & scan_counter[1]) | p1[5];
        rept2[0] <= (p2_turbo[0] & scan_counter[2]) | (p2_turbo[2] & scan_counter[1]) | p2[4];
        rept2[1] <= (p2_turbo[1] & scan_counter[2]) | (p2_turbo[3] & scan_counter[1]) | p2[5];
    end

    joy_in   <= joy_out_sel ? port_data[3:0] : port_data[7:4];

    if (joy_out_clr) begin
        joy_port <= 3'd0;
        joy_in   <= 4'h0;
    end else if (MULTITAP && joy_out_sel && !last_sel)
        joy_port <= joy_port + 3'd1;
end

endmodule

`default_nettype wire
