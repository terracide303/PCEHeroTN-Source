// Vendored from MSXnano-MiSTle/CoreSwitch's own copy (Apache-2.0,
// MiSTle-Dev/FPGA-Companion upstream). #30 made one deliberate change: added
// sdc_inst (source/fpga_companion/sdc.v, new, not vendored) and its ports,
// to decode the SDC target's (SPI target 3) core-initiated INSERTED/DIRECT
// commands -- the upstream copy left mcu_sdc_strobe/mcu_sdc_din wired to
// nothing at all (mcu_sdc_din tied to 8'h00), the same kind of silent gap
// that #32 found in the OSD path (missing menu ROM).
//
// #31 added a second: sdc_mcu_read_inst (source/fpga_companion/
// sdc_mcu_read.v), decoding the SDC target's MCU-INITIATED direction (CMD
// 1 STATUS, CMD 3 MCU_READ) -- the half sdc_inst never covered, and the
// real reason "no disk" showed up in the OSD file browser on real
// hardware: the companion's own file system reads raw SD sectors through
// the FPGA this way, not through sdc_inst's own INSERTED/DIRECT path at
// all. mcu_sdc_din now carries that module's own data_out instead of a
// hardcoded 0.
//
// #177 added a `buttons` input, passed straight to sysctrl's own `buttons`
// (upstream tied it to 2'b00 here). NanoMig drives the same sysctrl port
// with the Tang Nano 20K's S1/S2 (tang_nano20k_top.sv:513). Everything
// else in this file is unmodified.
module fpga_companion (
    input        clk,
    input        reset,
    input  [1:0] buttons,   // #177: {OSD button, MCU reset button} to sysctrl

    // interface to external FPGA companion
    inout [4:0]	m0s,
    // and internal
    input	spi_sclk,
    input	spi_csn,
    output	spi_dir,
    input	spi_dat,
    output	spi_irqn,

    //USB keyboard data
    output [127:0] keyboard,
    output [7:0] joystick0,
    output [7:0] joystick0_console,
    output [7:0] joystick1,
    output [7:0] joystick1_console,   // #153
    output [23:0] ws2812_color,

    // OSD channel (SPI target 2) forwarded to the video path, where
    // osd_u8g2 keeps the framebuffer and composites it onto the picture
    output       osd_strobe,
    output       osd_start,
    output [7:0] osd_data,

    // values set by the user in the OSD (sysctrl CMD 4). Ids and meanings
    // are documented in msxnano.xml -- keep the two in step.
    output [1:0] system_reset,
    output       system_turbo,
    output       system_turbo_boot,
    output       system_scanlines,
    output       system_wide_screen,
    output       system_stereo,
    output       system_second_scc,
    output [2:0] system_volume,
    output       system_pal,
    output [1:0] system_keyboard,
    output       system_db9_port,
    output [1:0] system_autofire,
    output       system_save,

    // SDC channel (SPI target 3), core-initiated direction only -- see
    // source/fpga_companion/sdc.v for the command layout and why CORE_RW
    // (per-sector) isn't decoded here.
    output        sdc_inserted_strobe,
    output [7:0]  sdc_inserted_drive,
    output [31:0] sdc_inserted_size,
    output        sdc_direct_strobe,
    output [7:0]  sdc_direct_drive,
    output [31:0] sdc_direct_start_sector,

    // SDC channel (SPI target 3), MCU-initiated direction -- see
    // source/fpga_companion/sdc_mcu_read.v for the real command layout
    // (checked against FPGA-Companion's own src/sdc.c and a second real
    // reference, NanoMig's src/misc/sd_card.v). Crossed into clk_sys by
    // rtl/rom_sdc_loader.v, which owns the actual physical SD read.
    output        sdc_mcu_read_req_toggle,
    output [31:0] sdc_mcu_read_sector,
    input         sdc_mcu_read_ready_toggle,
    output [8:0]  sdc_mcu_buf_addr,
    input  [7:0]  sdc_mcu_buf_dout,

    // #31: real hardware finding -- see sdc_mcu_read.v's own port comment.
    // Already synchronised into this (clk_pixel) domain by the caller.
    input         sdc_card_ready,
    input  [1:0]  sdc_card_type,

    // #31 round 8: CORE_RW, the general (fragmentation-safe) sector
    // request protocol -- see sdc_mcu_read.v's own port comments for the
    // full story. want/lsector/local_busy already synchronised into this
    // (clk_pixel) domain by the caller, same as card_ready above;
    // reply_toggle/reply_psector are this module's own output, crossed
    // back into clk_sys by the caller the same way sdc_mcu_read_ready_toggle
    // already is.
    input         sdc_core_rw_want,
    input  [31:0] sdc_core_rw_lsector,
    output        sdc_core_rw_reply_toggle,
    output [31:0] sdc_core_rw_reply_psector,
    input         sdc_core_rw_local_busy,

    // #31 round 10: deliberately NOT the same signal as sdc_core_rw_want
    // above -- see this port's own use at int_in's instantiation below for
    // the real reasoning (a genuine, ~6ms-delayed version of the same
    // level, so the interrupt can never fire while the companion firmware
    // is still mid-transaction on the very command that caused it).
    input         sdc_core_rw_irq
);

wire mcu_hid_strobe;
wire mcu_sys_strobe;
wire mcu_osd_strobe;
wire mcu_sdc_strobe;

wire mcu_start;
wire spi_intn;
wire [7:0] mcu_data_out;

// hand the OSD byte stream out to the video path. mcu_osd_din stays 0:
// the OSD is write-only from the MCU, nothing is ever read back from it.
assign osd_strobe = mcu_osd_strobe;
assign osd_start  = mcu_start;
assign osd_data   = mcu_data_out;
wire [7:0] sys_data_out;
wire [7:0] hid_data_out;

//assign m0s[4] = spi_intn;

// -------------------------- M0S MCU interface -----------------------
// intn and dout are outputs driven by the FPGA to the MCU
// din, ss and clk are inputs coming from the MCU
// onboard connection to on-board BL616

assign spi_dir = spi_io_dout;
assign m0s[4:0] = { spi_intn, 3'bzzz, spi_io_dout };
assign spi_irqn = spi_intn;

// by default the internal SPI is being used. Once there is
// a select from the external spi, then the connection is
// being switched
reg spi_ext;
always @(posedge clk) begin
    if(reset)
        spi_ext = 1'b0;
    else begin
        // spi_ext is activated once the m0s pins 2 (ss or csn) is
        // driven low by the m0s dock. This means that a m0s dock
        // is connected and the FPGA switches its inputs to the
        // m0s. Until then the inputs of the internal BL616 are
        // being used.
        if(m0s[2] == 1'b0)
            spi_ext = 1'b1;
    end
end

// switch between internal SPI connected to the on-board bl616
// or to the external one possibly connected to a M0S Dock
wire spi_io_din = spi_ext?m0s[1]:spi_dat;
wire spi_io_ss = spi_ext?m0s[2]:spi_csn;
wire spi_io_clk = spi_ext?m0s[3]:spi_sclk;

mcu_spi mcu (
        .clk(clk),
        .reset(reset),

        .spi_io_ss(spi_io_ss),
        .spi_io_clk(spi_io_clk),
        .spi_io_din(spi_io_din),
        .spi_io_dout(spi_io_dout),

        .mcu_sys_strobe(mcu_sys_strobe),
        .mcu_hid_strobe(mcu_hid_strobe),
        .mcu_osd_strobe(mcu_osd_strobe),
        .mcu_sdc_strobe(mcu_sdc_strobe),
        .mcu_start(mcu_start),
        .mcu_dout(mcu_data_out),
        .mcu_sys_din(sys_data_out),
        .mcu_hid_din(hid_data_out),
        .mcu_osd_din(8'b00000000),
        .mcu_sdc_din(mcu_sdc_din)
        );

wire [7:0] mcu_sdc_din;

sdc sdc_inst (
        .clk(clk),
        .reset(reset),

        .data_in_strobe(mcu_sdc_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),

        .inserted_strobe(sdc_inserted_strobe),
        .inserted_drive(sdc_inserted_drive),
        .inserted_size(sdc_inserted_size),
        .direct_strobe(sdc_direct_strobe),
        .direct_drive(sdc_direct_drive),
        .direct_start_sector(sdc_direct_start_sector)
        );

sdc_mcu_read sdc_mcu_read_inst (
        .clk(clk),
        .reset(reset),

        .data_in_strobe(mcu_sdc_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),
        .data_out(mcu_sdc_din),

        .mcu_read_req_toggle  (sdc_mcu_read_req_toggle),
        .mcu_read_sector      (sdc_mcu_read_sector),
        .mcu_read_ready_toggle(sdc_mcu_read_ready_toggle),
        .buf_addr             (sdc_mcu_buf_addr),
        .buf_dout             (sdc_mcu_buf_dout),

        .card_ready(sdc_card_ready),
        .card_type (sdc_card_type),

        .core_rw_want      (sdc_core_rw_want),
        .core_rw_lsector   (sdc_core_rw_lsector),
        .core_rw_reply_toggle (sdc_core_rw_reply_toggle),
        .core_rw_reply_psector(sdc_core_rw_reply_psector),
        .core_rw_local_busy(sdc_core_rw_local_busy)
        );

wire [7:0] int_ack;
wire hid_int;
wire hid_iack = int_ack[1];

hid hid_inst (
        .clk(clk),
        .reset(reset),

         // interface to receive user data from MCU (mouse, kbd, ...)
        .data_in_strobe(mcu_hid_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),
        .data_out(hid_data_out),

        // input local db9 port events to be sent to MCU. Changes also trigger
        // an interrupt, so the MCU doesn't have to poll for joystick events
        //.db9_port( db9_joy ),
        .irq( hid_int ),
        .iack( hid_iack ),

        //.mouse(hid_mouse),
        .keyboard(keyboard),
        .joystick0(joystick0),
        .joystick0_console(joystick0_console),
        .joystick1(joystick1),
        .joystick1_console(joystick1_console)   // #153
         );

// #31 round 10: round 9's own real follow-up task, done -- see the full
// reasoning at int_in's own instantiation below. 1 = an emergency escape
// hatch back to round 9's own confirmed-safe state (interrupt fully
// tied 0) if round 10's delayed trigger ever needs to be ruled out on
// real hardware; 0 is the real, intended state now.
// #31 round 15: re-enabled (0) to test round 15's own real fix -- see
// sdc_irq_flag's own declaration below.
localparam DISABLE_SDC_IRQ = 0;

// #31 round 12, real hardware root cause -- round 10/11's own diagnostic
// trace (rtl/pcehero_nano_top.v's own sticky bits, corrected read) showed
// the interrupt DOES fire and the sequencer DOES start, but NO CORE_RW
// reply EVER comes back -- hung, not crashed-then-recovered, even capped
// at 4 sectors (round 11) instead of a real file's ~512, ruling out "too
// many interrupts" as the cause. Checked hid.v's OWN real, working
// interrupt (the only other one in this file) directly, not assumed:
// `irq` there is a proper one-shot flag -- set once on a real edge,
// EXPLICITLY held off from firing again until the MCU has actually
// serviced it (CMD 4, `irq_enable <= 1'b1` only then) -- never a
// sustained level. Round 10/11's own sdc_core_rw_irq was wired as a
// sustained LEVEL instead (tied directly to core_rw_want, staying
// asserted the WHOLE round trip) -- if the MCU's own main loop polls
// faster than one round trip takes (very likely), it would see the same
// pending interrupt on every poll and could re-invoke sdc_handle_event()
// for the SAME still-outstanding request repeatedly, sending overlapping
// SPI_SDC_CORE_RW commands on the one physical bus before the first is
// even done -- a real, concrete hang mechanism, not hypothetical.
// #31 round 15, real hardware root cause found -- diffed against a real,
// working reference (C64Nano's own source/misc/sd_card.v, its own CORE_RW
// interrupt: "iack clears interrupt", fetched and read directly, not
// guessed) and against hid_iack/hid.v above, the only other real
// interrupt in THIS codebase. Both clear their own irq bit IMMEDIATELY on
// the firmware's own int_ack, decoupled from whether the actual operation
// has finished -- hid.v's irq_enable (a SEPARATE gate, re-armed only once
// the MCU does its own real CMD-4 read) is what actually prevents a
// premature re-trigger, not the ack timing. Round 12's own version below
// got this backwards: it held sdc_irq_flag (and so int_out_n, the
// physical shared IRQ line, RP2040-side GPIO_IRQ_LEVEL_LOW per
// mcu_hw_rp2040.c) asserted for the ENTIRE CORE_RW round trip, only
// clearing on core_rw_reply_toggle -- i.e. only once our OWN local SD
// read finishes, which is many MCU poll cycles after the interrupt first
// fired. Since the RP2040's main loop re-arms its GPIO IRQ (mcu_hw_irq_ack())
// right before blocking again, a STILL-LOW shared line at that point
// re-triggers immediately -- the MCU re-enters sdc_handle_event() for the
// SAME still-in-flight request and can send a second, overlapping
// SPI_SDC_CORE_RW while the first is still being serviced, exactly the
// hazard round 12's own comment (below) already worried about, just
// reached through a different path (GPIO level re-arm, not repeated
// polling). Real fix: a genuine sdc_iack (int_ack[3], mirroring
// hid_iack's own int_ack[1] below) clears sdc_irq_flag the instant
// firmware acks it -- safe to do immediately, same as hid.v, because
// sdc_irq_flag can only be SET again on a fresh rising edge of
// sdc_core_rw_irq, which cannot happen until core_rw_want itself drops
// and re-asserts for a genuinely new request (rom_sdc_loader.v's own
// sequencer, unchanged this round) -- there is no separate "irq_enable"
// gate needed here the way hid.v has one, the edge-detect on set already
// provides it.
//
// Round 12's own original comment, kept for the still-true half (the
// EDGE-triggered SET side, unchanged this round): set once on
// core_rw_irq's rising edge (the real "this request was serviced" event,
// this module's own equivalent of hid.v's CMD-4 read) -- never a bare
// level.
reg sdc_irq_flag              = 1'b0;
reg sdc_core_rw_irq_d         = 1'b0;
wire sdc_iack = int_ack[3];
always @(posedge clk) begin
    if (reset) begin
        sdc_irq_flag               <= 1'b0;
        sdc_core_rw_irq_d          <= 1'b0;
    end else begin
        sdc_core_rw_irq_d          <= sdc_core_rw_irq;

        if (sdc_core_rw_irq && !sdc_core_rw_irq_d)
            sdc_irq_flag <= 1'b1;
        else if (sdc_iack)
            sdc_irq_flag <= 1'b0;
    end
end

sysctrl sysctrl (
        .clk(clk),
        .reset(reset),

         // interface to send and receive generic system control
        .data_in_strobe(mcu_sys_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),
        .data_out(sys_data_out),

        
        // #31 round 8: bit 3 (irq 3 = SDC, src/sysctrl.c's own
        // sys_handle_interrupts() dispatch table -- fetched and read
        // directly) was hard-tied 0 -- the MCU's main loop only ever calls
        // sdc_handle_event() (the function that answers a CORE_RW request)
        // when this bit is set on a sys_irq_ctrl() poll. Without it, the
        // MCU never even looks at the STATUS response CORE_RW's request
        // bit lives in, regardless of how correctly that response is
        // driven -- a real, separate requirement from the STATUS/CORE_RW
        // byte protocol itself.
        //
        // #31 round 9, CONFIRMED ROOT CAUSE -- Dennis's own real report:
        // selecting a game in the OSD crashed it, real hardware, every
        // time, on round 8's build. This was the FIRST time this
        // interrupt bit had ever actually asserted to a real MCU
        // (permanently 0 before round 8), firing within a few clk_pixel
        // cycles of the SAME INSERTED command the MCU's own
        // sdc_image_open() is still sending as part of the very keypress
        // that triggers it -- a real reentrancy hazard if the companion
        // firmware's own interrupt handling isn't safe against firing
        // while still mid-transaction. Round 9 confirmed this by removing
        // the interrupt entirely (DISABLE_SDC_IRQ=1) -- crash gone, but
        // with nothing prompting the MCU, a selection became a safe
        // no-op instead of a working reload.
        //
        // #31 round 10: rtl/pcehero_nano_top.v's own new sdc_core_rw_irq
        // (search that name there) is a GENUINE, separate signal from
        // sdc_core_rw_want above, delayed ~6ms behind it -- removed the
        // reentrancy window round 9 found (the MCU's own sdc_image_open()
        // call cannot still be running ~6ms later). Confirmed on real
        // hardware this DID stop the original crash-on-select symptom,
        // but round 11 found a DIFFERENT real fault behind it (see
        // sdc_irq_flag's own declaration above) -- a permanent hang, not
        // a crash, so "the crash is gone" was true but incomplete.
        //
        // #31 round 12: this now feeds sdc_irq_flag (a real, one-shot,
        // hid.v-shaped edge notification -- see its own declaration
        // above for the full reasoning) instead of the bare level
        // directly. The STATUS response itself is unaffected (still
        // driven from sdc_core_rw_want, unchanged, see sdc_mcu_read.v) --
        // passive data the MCU only reads when it happens to poll, never
        // something that pushes into its own call stack, so it never
        // needed either the delay or the edge-shaping the interrupt
        // needed.
        .int_out_n(spi_intn),
        .int_in( { 4'b0000, (DISABLE_SDC_IRQ ? 1'b0 : sdc_irq_flag), 1'b0, hid_int, 1'b0 }),
        .int_ack( int_ack ),

        .buttons( buttons ),
        .leds(system_leds),
        .color(ws2812_color),

        .system_reset(system_reset),
        .system_turbo(system_turbo),
        .system_turbo_boot(system_turbo_boot),
        .system_scanlines(system_scanlines),
        .system_wide_screen(system_wide_screen),
        .system_stereo(system_stereo),
        .system_second_scc(system_second_scc),
        .system_volume(system_volume),
        .system_pal(system_pal),
        .system_keyboard(system_keyboard),
        .system_db9_port(system_db9_port),
        .system_autofire(system_autofire),
        .system_save(system_save)
         );   

endmodule