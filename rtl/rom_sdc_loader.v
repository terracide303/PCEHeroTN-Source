//
// rom_sdc_loader.v -- #30/#31: copy a ROM straight off the SD card into
// SDRAM, once the OSD's file browser has picked a contiguous file and the
// companion MCU has said so over SPI target 3 (source/fpga_companion/sdc.v).
//
// WHY THIS EXISTS, not SPI_SDC_CORE_RW
// -------------------------------------
// FPGA-Companion's own src/sdc.c (fetched and read directly, #30's own
// ticket note has the URL) sends SPI_SDC_DIRECT with a single starting
// *physical* sector once a chosen file is contiguous on the card -- the
// normal case for a plain ROM on a normal filesystem. From that one number
// the core can read the file sequentially on its own, using its own SD
// pins, with no further companion involvement. Confirmed against a second
// real reference (NanoMig's top.sv) before committing to this design: its
// `sd_card` module takes rsector/rstart straight from the chipset, on its
// own physical pins, zero companion-SPI traffic for the bytes themselves.
// SPI_SDC_CORE_RW (the per-sector core-to-MCU request/response command, for
// non-contiguous images) is not implemented -- not needed for this job.
//
// CLOCK DOMAINS -- a REAL crossing, not eliminated
// --------------------------------------------------
// sdc.v/fpga_companion_inst live on clk_pixel (matches every other
// companion-SPI consumer in this project, see rtl/pcehero_nano_top.v's own
// #32 CDC fix). This module's SD-card read state machine and its SDRAM
// write port want clk_sys instead: sd_reader.sv (below) needs a clock in
// its documented 25-50 MHz bucket, and rom_loader.v's own ram_req/ram_busy
// SDRAM port -- the port this module is meant to plug into, same shape, for
// #31 to switch between them -- is clk_sys. Unlike #32's CDC bug, which got
// fixed by MATCHING clocks because there was no real reason for the
// mismatch, here both sides have a real reason to differ, so the crossing
// has to be handled for real: a toggle-and-resync pulse synchronizer for
// direct_strobe/inserted_strobe (mcu_clk domain -> clk domain), and a plain
// combinational read of direct_start_sector/inserted_size at the moment the
// synchronized pulse lands -- safe because those registers are quasi-static
// (set once per file, held for the whole multi-millisecond load that
// follows), the textbook exception to needing a full bus synchronizer.
//
// SDRAM PORT SHAPE
// -----------------
// Deliberately mirrors rom_loader.v's own ram_addr[22:0]/ram_din[7:0]/
// ram_req/ram_write/ram_busy req-then-busy-then-drop handshake (S_WRITE /
// S_WRDONE there) byte for byte, so #31 can swap the two loaders on the
// same shared port without inventing a second convention. SDRAM_BASE
// defaults to 0 (bank 0), matching rom_loader.v's own default and the
// address map note in that file's header.
//
// LAST-SECTOR OVERSPILL, noted not solved
// -----------------------------------------
// sd_reader.sv always reads a full 512-byte sector; if the file size is not
// a multiple of 512, the tail sector's unused bytes still get written past
// the true end of the ROM. Harmless for a load-once-at-boot bank-0 ROM
// region as long as nothing meaningful sits immediately after it and the
// CPU-side reader never addresses past ROM_BYTES -- #31's problem to check
// against whatever it puts next in SDRAM, not solved here.
//
// CLOSES(sim): sim/tb_rom_sdc_loader.v -- PASS, 0 errors. Drives this
// module against sim/vendor/sdModel.v (a real behavioural SD card,
// OpenCores, patched for real bugs found along the way -- see that file's
// own header and docs/PLAN.md #30's note for what and why) for a full
// 2-sector, sector-aligned load; every one of the 1024 bytes landed at the
// right SDRAM address with the right value. Found and fixed a real design
// bug in the process, not just a testbench quirk: see req_pending's own
// comment below.
//
// NOT YET instantiated anywhere in rtl/pcehero_nano_top.v or
// build_nano.tcl (no SD pins in pcehero_nano.cst yet either) -- no Gowin
// build with this module included, no hardware trial. That's #31's own
// integration job: wire this in alongside rom_loader.v on the shared
// SDRAM port, per Dennis's own call recorded on that ticket (SD loading
// replaces the flash-boot path, not coexists with it).
//

module rom_sdc_loader #(
    parameter [22:0] SDRAM_BASE  = 23'h000000,  // bank 0, matches rom_loader.v
    parameter [2:0]  SD_CLK_DIV  = 3'd2,        // clk is 25~50 MHz (clk_sys ~43.2 MHz)
    // sd_reader.sv's own SIMULATE: shrinks its init-clock divider and CMD0/
    // CMD16 wait counts by roughly 10x/100x. **MUST be 0 for real hardware**
    // -- only a testbench should ever set this to 1, or the real card won't
    // get the wait time SD spec's own power-up sequence needs.
    parameter        SD_SIMULATE = 0
) (
    input  wire        clk,        // clk_sys -- SD read + SDRAM write domain
    input  wire        rstn,

    input  wire        mcu_clk,    // clk_pixel -- matches sdc.v/fpga_companion_inst

    // physical SD card pins (Tang Nano 20K onboard slot: sd_sclk=83,
    // sd_cmd=82, sd_dat0=84, sd_dat1=85, sd_dat2=80, sd_dat3=81 -- real
    // numbers from MSXnano-MiSTle's own working tang9k.cst, not yet added
    // to pcehero_nano.cst since nothing instantiates this module yet)
    output wire        sd_sclk,
    inout               sd_cmd,
    inout               sd_dat0,
    output wire         sd_dat1,   // tied high -- keeps the card OUT of native
    output wire         sd_dat2,   // 4-bit SD-bus mode, per sd_reader.sv's own
    output wire         sd_dat3,   // upstream comment (this design only uses
                                    // sdclk/sdcmd/sddat0)

    // source/fpga_companion/sdc.v's outputs, mcu_clk (clk_pixel) domain --
    // do NOT sample these directly in the clk domain below, see header
    input  wire         mcu_direct_strobe,
    input  wire [31:0]  mcu_direct_start_sector,
    input  wire         mcu_inserted_strobe,
    input  wire [31:0]  mcu_inserted_size,

    // memory_ctrl-shaped CPU/SDRAM write port -- same shape as
    // rom_loader.v's own, so #31 can share the one physical port
    output reg  [22:0] ram_addr,
    output reg  [7:0]  ram_din,
    output reg         ram_req,
    output reg         ram_write,
    input  wire        ram_busy,

    // diagnostics -- cheap to expose, useful for jcapture2 self-verification
    // later (#30's own CLOSES text) without adding a second probe module
    output wire         loading,        // a file is being read right now
    output wire         load_done,      // one-cycle pulse: file fully written
    output wire [15:0]  sectors_total,
    output wire [15:0]  sector_idx_out,
    output wire  [3:0]  sd_card_stat,   // sd_reader.sv's own card_stat
    output wire  [1:0]  sd_card_type    // 0=unknown,1=SDv1,2=SDv2,3=SDHCv2
);

// ---------------------------------------------------------------------
// mcu_clk -> clk pulse synchronizer. Toggle-on-strobe in the source
// domain, 2-flop resync + edge-detect in the destination domain -- the
// standard safe pattern for crossing a single-cycle pulse between two
// clocks with no fixed phase relationship. direct_start_sector/
// inserted_size themselves are read combinationally, NOT resynchronised
// bit-by-bit: they are quasi-static (written once per file, held for the
// whole load), so by the time the synchronized pulse below has resolved
// (multiple clk cycles after the source toggle), the source register has
// long since settled -- the standard exception to needing a full bus
// synchronizer. See this file's own header for why the crossing can't
// just be eliminated by matching clocks, unlike #32's CDC bug.
// ---------------------------------------------------------------------

reg direct_toggle_mcu = 1'b0, inserted_toggle_mcu = 1'b0;
always @(posedge mcu_clk) begin
    if (mcu_direct_strobe)   direct_toggle_mcu   <= ~direct_toggle_mcu;
    if (mcu_inserted_strobe) inserted_toggle_mcu <= ~inserted_toggle_mcu;
end

reg [2:0] direct_sync   = 3'b000;
reg [2:0] inserted_sync = 3'b000;
always @(posedge clk) begin
    direct_sync   <= {direct_sync[1:0],   direct_toggle_mcu};
    inserted_sync <= {inserted_sync[1:0], inserted_toggle_mcu};
end
wire direct_pulse   = direct_sync[2]   ^ direct_sync[1];
wire inserted_pulse = inserted_sync[2] ^ inserted_sync[1];

// latched once, on inserted_pulse -- held until the next one
reg [31:0] file_size = 32'd0;
always @(posedge clk) if (inserted_pulse) file_size <= mcu_inserted_size;

// ---------------------------------------------------------------------
// wondertang/sd_reader.sv -- vendored, real, working reference
// (MSXnano-MiSTle's own CAPABILITY.md: "working, CMD24 writes included"),
// SPI mode only (sdclk/sdcmd/sddat0), see source/fpga_companion/
// wondertang/ for the license notes (BSD-2-Clause + a separately-licensed
// LGPL crc16.v dependency it instantiates internally).
// ---------------------------------------------------------------------

wire        rd_busy, rd_done;
wire        outen;
wire [8:0]  outaddr;
wire [7:0]  outbyte;
reg         rstart;
reg  [31:0] rsector;

sd_reader #(
    .CLK_DIV (SD_CLK_DIV),
    .SIMULATE(SD_SIMULATE)
) sd_reader_inst (
    .rstn         (rstn),
    .clk          (clk),
    .sdclk        (sd_sclk),
    .sdcmd        (sd_cmd),
    .sddat0       (sd_dat0),
    .card_stat    (sd_card_stat),
    .card_type    (sd_card_type),
    .rstart       (rstart),
    .rsector      (rsector),
    .rbusy        (rd_busy),
    .rdone        (rd_done),
    .outen        (outen),
    .outaddr      (outaddr),
    .outbyte      (outbyte),
    .wstart       (1'b0),          // read-only client -- this loader never writes the card
    .inbyte       (8'h00),
    .c_size       (),
    .c_size_mult  (),
    .read_bl_len  (),
    .mid          (),
    .oid          (),
    .pnm          (),
    .psn          (),
    .crc_error    (),
    .timeout_error(),
    .init         (1'b1)   // only ever consulted in STANDBY (sd_reader.sv's own
                            // case statement) -- tying it high starts the one
                            // real init sequence at reset release and is then
                            // ignored, no separate one-shot needed
);

assign sd_dat1 = 1'b1;
assign sd_dat2 = 1'b1;
assign sd_dat3 = 1'b1;

// ---------------------------------------------------------------------
// Sector sequencer -- waits for the card to come out of its power-on
// init (rd_busy is high from STANDBY through the whole CMD0..CMD7
// sequence, sd_reader.sv's own rbusy = sdcmd_stat != IDLING), then waits
// for a direct_pulse, then walks rsector = start_sector .. start_sector +
// sectors_total-1, one rstart pulse per sector, mirroring rom_loader.v's
// own ram_req/ram_busy req-then-wait-rise-then-wait-fall shape.
// ---------------------------------------------------------------------

localparam S_INIT   = 3'd0;   // waiting for the card's own power-on init
localparam S_IDLE   = 3'd1;   // ready, waiting for direct_pulse
localparam S_RSTART = 3'd2;   // pulse rstart, wait for rd_busy to rise
localparam S_RWAIT  = 3'd3;   // wait for rd_busy to fall (sector done)
localparam S_NEXT   = 3'd4;   // advance to the next sector or finish

reg [2:0]  state = S_INIT;
reg [31:0] start_sector;
reg [15:0] sectors_total_r;
reg [15:0] sector_idx;
reg [22:0] sector_base_addr;   // SDRAM_BASE + sector_idx*512, held for the
                                // write-catcher below
reg        load_done_r;

// req_pending latches a direct_pulse REGARDLESS of state -- found by
// simulation, not by inspection: the companion MCU can legitimately send
// INSERTED/DIRECT (the OSD file pick) before the SD card's own power-on
// init has finished, since the two are on unrelated timelines. Without
// this latch, a direct_pulse arriving during S_INIT (a one-shot pulse) is
// simply gone by the time S_IDLE is reached, and the load never starts --
// this actually happened in this file's own first testbench run, not a
// hypothetical.
reg        req_pending = 1'b0;
reg [31:0] req_start_sector;
reg [31:0] req_file_size;

always @(posedge clk) begin
    if (!rstn) begin
        req_pending <= 1'b0;
    end else if (direct_pulse) begin
        req_pending      <= 1'b1;
        req_start_sector <= mcu_direct_start_sector;
        req_file_size    <= file_size;
    end else if (state == S_IDLE && req_pending) begin
        req_pending <= 1'b0;   // consumed below, same cycle
    end
end

always @(posedge clk) begin
    load_done_r <= 1'b0;
    rstart      <= 1'b0;

    if (!rstn) begin
        state <= S_INIT;
    end else begin
        case (state)
            S_INIT: if (!rd_busy) state <= S_IDLE;

            S_IDLE: if (req_pending) begin
                start_sector     <= req_start_sector;
                // ceil(file_size / 512): file_size was latched on the
                // INSERTED that precedes this DIRECT (src/sdc.c's own
                // sdc_image_inserted() always runs before
                // sdc_image_enable_direct() -- ticket #30's own note)
                sectors_total_r  <= (req_file_size[31:9]) + (|req_file_size[8:0]);
                sector_idx       <= 16'd0;
                sector_base_addr <= SDRAM_BASE;
                state            <= S_RSTART;
            end

            S_RSTART: begin
                rsector <= start_sector + {16'd0, sector_idx};
                rstart  <= 1'b1;
                if (rd_busy) state <= S_RWAIT;
            end

            S_RWAIT: if (!rd_busy) state <= S_NEXT;

            S_NEXT: begin
                if (sector_idx + 16'd1 >= sectors_total_r) begin
                    load_done_r <= 1'b1;
                    state       <= S_IDLE;
                end else begin
                    sector_idx       <= sector_idx + 16'd1;
                    sector_base_addr <= sector_base_addr + 23'd512;
                    state            <= S_RSTART;
                end
            end

            default: state <= S_INIT;
        endcase
    end
end

assign loading        = (state != S_INIT) && (state != S_IDLE);
assign load_done       = load_done_r;
assign sectors_total   = sectors_total_r;
assign sector_idx_out   = sector_idx;

// ---------------------------------------------------------------------
// Write-catcher -- turns each outen/outaddr/outbyte pulse from
// sd_reader_inst into one SDRAM write, same req-then-busy-then-drop
// handshake as rom_loader.v's S_WRITE/S_WRDONE. Decoupled from the
// sector sequencer above on purpose: outen pulses arrive on the SD
// card's own much slower electrical clock (one byte per 8 SD-bit-clocks,
// i.e. dozens of `clk` cycles at SD_CLK_DIV=2), so there is always ample
// slack for a several-cycle SDRAM round trip between bytes without a
// FIFO.
// ---------------------------------------------------------------------

localparam W_IDLE = 2'd0;   // waiting for the next outen pulse
localparam W_REQ  = 2'd1;   // req+write asserted, waiting for ram_busy to rise
localparam W_WAIT = 2'd2;   // req dropped, waiting for ram_busy to fall

reg [1:0]  w_state = W_IDLE;
reg [22:0] hold_addr;
reg [7:0]  hold_din;

always @(posedge clk) begin
    if (!rstn) begin
        w_state   <= W_IDLE;
        ram_req   <= 1'b0;
        ram_write <= 1'b0;
    end else begin
        case (w_state)
            W_IDLE: if (outen) begin
                // outen is a single-cycle pulse -- latch address/data now,
                // the req+busy handshake below spans many more cycles than
                // outen stays high for
                hold_addr <= sector_base_addr + {14'd0, outaddr};
                hold_din  <= outbyte;
                w_state   <= W_REQ;
            end

            W_REQ: begin
                ram_addr  <= hold_addr;
                ram_din   <= hold_din;
                ram_write <= 1'b1;
                ram_req   <= 1'b1;
                if (ram_busy) w_state <= W_WAIT;
            end

            W_WAIT: begin
                ram_req <= 1'b0;
                if (!ram_busy) w_state <= W_IDLE;
            end

            default: w_state <= W_IDLE;
        endcase
    end
end

endmodule
