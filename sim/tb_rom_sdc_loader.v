// #30 -- CLOSES(sim), full pipeline: rtl/rom_sdc_loader.v drives the real
// (vendored) wondertang/sd_reader.sv against sim/vendor/sdModel.v, a real
// behavioural SD card (OpenCores, LGPL -- see sim/vendor/README.md for why
// this one and not something NanoMig/MiSTeryNano ship, neither of which
// has an SD card sim model of their own). Drives mcu_inserted_strobe/
// mcu_direct_strobe directly (the already-proven output shape of
// source/fpga_companion/sdc.v, see sim/tb_sdc.v) rather than re-driving
// raw SPI bytes through sdc.v again -- that decode is already closed.
//
// sim/vendor/testdata/ramdisk_test.hex plants a known 1024-byte pattern
// (byte[i] = i & 0xff) at byte offset 0xC800 (sector 100 * 512), a
// 2-sector, sector-aligned file -- the simplest real case. Mimics an
// INSERTED (size=1024) followed by a DIRECT (start_sector=100), the same
// order src/sdc.c's own sdc_image_inserted()/sdc_image_enable_direct()
// use (#30's ticket note has the source).
//
// Two independent, deliberately non-integer-multiple clocks (clk 23 ns,
// mcu_clk 34 ns) -- exercises the real clk_pixel -> clk_sys crossing this
// module's own header describes, not just a same-clock same-domain check.
//
// Build / run: sh sim/run_rom_sdc_loader.sh
// #137: -DHDR runs the headered variant -- ramdisk_hdr_test.hex plants
// 512 bytes of 0xEE (a copier header) then the same 1024-byte pattern, and
// INSERTED says size=1536 (bit 9 set). Pass = the header never reaches
// SDRAM, the pattern lands at 0, rom_sectors=2. sh sim/run_rom_sdc_loader.sh hdr
`timescale 1ns/1ps

module tb_rom_sdc_loader;

    reg clk = 0;
    reg mcu_clk = 0;
    reg rstn = 0;

    always #11.5 clk     = ~clk;     // ~43.5 MHz, matches real clk_sys's bucket
    always #17   mcu_clk = ~mcu_clk; // ~29.4 MHz, close to real clk_pixel, and NOT
                                      // a clean multiple of clk's period on purpose

    // ---- stimulus: mimics sdc.v's own output shape, mcu_clk domain ----
    reg        mcu_direct_strobe = 0;
    reg [31:0] mcu_direct_start_sector = 0;
    reg        mcu_inserted_strobe = 0;
    reg [31:0] mcu_inserted_size = 0;

    // ---- SD physical bus ----
    wire        sd_sclk;
    wire        sd_cmd_net;
    wire [3:0]  sd_dat_bus;

    // ---- SD-write want/ack port, rom_loader.v mimicked with a one-cycle-
    // to-capture-then-ack responder (#31 round 21 -- see rtl/rom_loader.v's
    // own S_SDCWRITE/S_SDCWRITE2 for what the real responder does) -- just
    // enough to check WHAT gets written WHERE, not a claim about
    // rom_loader.v's exact real timing ----
    wire [22:0] sdc_write_addr;
    wire [7:0]  sdc_write_din;
    wire        sdc_want_write;
    reg         sdc_want_write_d = 0;
    reg         sdc_write_ack_r  = 0;
    reg [7:0]   captured_mem [0:2047];
    integer     writes_seen = 0;

    // edge-detect want (held, not pulsed, until acked) -- same idiom this
    // file used for ram_req/ram_req_d before #31 round 21's port rename,
    // so a held want captures exactly once, not once per cycle it's high.
    always @(posedge clk) begin
        sdc_want_write_d <= sdc_want_write;
        sdc_write_ack_r  <= sdc_want_write && !sdc_want_write_d;
        if (sdc_want_write && !sdc_want_write_d) begin
            captured_mem[sdc_write_addr] <= sdc_write_din;
            writes_seen <= writes_seen + 1;
        end
    end

    wire        loading, load_done;
    wire [15:0] sectors_total, sector_idx_out, rom_sectors;
    wire        header_skipped;
`ifdef HDR
    localparam [31:0] FILE_SIZE = 32'd1536;
    localparam        RAMDISK   = "sim/vendor/testdata/ramdisk_hdr_test.hex";
    localparam        WANT_HDR  = 1'b1;
`else
    localparam [31:0] FILE_SIZE = 32'd1024;
    localparam        RAMDISK   = "sim/vendor/testdata/ramdisk_test.hex";
    localparam        WANT_HDR  = 1'b0;
`endif
    wire [3:0]  sd_card_stat;
    wire [1:0]  sd_card_type;

    rom_sdc_loader #(
        .SDRAM_BASE (23'h000000),
        .SD_CLK_DIV (3'd2),
        .SD_SIMULATE(1)
    ) dut (
        .clk    (clk),
        .rstn   (rstn),
        .mcu_clk(mcu_clk),

        .sd_sclk (sd_sclk),
        .sd_cmd  (sd_cmd_net),
        .sd_dat0 (sd_dat_bus[0]),
        .sd_dat1 (sd_dat_bus[1]),
        .sd_dat2 (sd_dat_bus[2]),
        .sd_dat3 (sd_dat_bus[3]),

        .mcu_direct_strobe      (mcu_direct_strobe),
        .mcu_direct_start_sector(mcu_direct_start_sector),
        .mcu_inserted_strobe    (mcu_inserted_strobe),
        .mcu_inserted_size      (mcu_inserted_size),

        // MCU-read path -- not this testbench's job (see
        // sim/tb_sdc_mcu_read.v), tied inert so the core-read regression
        // stays deterministic
        .mcu_read_req_toggle   (1'b0),
        .mcu_read_sector       (32'd0),
        .mcu_read_ready_toggle (),
        .mcu_buf_addr          (9'd0),
        .mcu_buf_dout          (),

        .sdc_want_write (sdc_want_write),
        .sdc_write_addr (sdc_write_addr),
        .sdc_write_din  (sdc_write_din),
        .sdc_write_ack  (sdc_write_ack_r),

        .loading        (loading),
        .load_done      (load_done),
        .sectors_total  (sectors_total),
        .sector_idx_out (sector_idx_out),
        .rom_sectors    (rom_sectors),
        .header_skipped (header_skipped),
        .sd_card_stat   (sd_card_stat),
        .sd_card_type   (sd_card_type),

        .core_rw_want          (core_rw_want),
        .core_rw_lsector       (core_rw_lsector),
        .core_rw_reply_toggle  (core_rw_reply_toggle),
        .core_rw_reply_psector (core_rw_reply_psector),
        .core_rw_local_busy    ()
    );

    // #31 round 8: the core sequencer now triggers on INSERTED alone and
    // resolves every sector via CORE_RW -- DIRECT (still sent by this
    // testbench's own stimulus below, unchanged) no longer starts
    // anything by itself. A real MCU-side responder is required or this
    // load never begins (see rtl/rom_sdc_loader.v's own sequencer header).
    // Identity mapping (physical = logical + 100) matches this file's own
    // well-behaved, CONTIGUOUS fixture -- the fragmented-file case is
    // sim/tb_rom_sdc_loader_corerw.v's own, separate job.
    wire        core_rw_want;
    wire [31:0] core_rw_lsector;
    reg         core_rw_reply_toggle  = 1'b0;
    reg  [31:0] core_rw_reply_psector = 32'd0;
    always @(posedge core_rw_want) begin
        repeat (200) @(posedge clk);
        core_rw_reply_psector = core_rw_lsector + 32'd100;
        @(posedge clk);
        core_rw_reply_toggle = ~core_rw_reply_toggle;
    end

    sdModel #(
        .ramdisk  (RAMDISK),
        .log_file ("sim/rom_sdc_loader_sdmodel.log")   // sdModel.v $finish's at
                                                          // time 0 if this can't
                                                          // be opened -- must be
                                                          // a real writable path
    ) card (
        .sdClk (sd_sclk),
        .cmd   (sd_cmd_net),
        .dat   (sd_dat_bus)
    );

    integer errors = 0;
    integer i;

    task send_mcu_pulse;   // one mcu_clk cycle, matching sdc.v's own strobe shape
        input is_direct;
        begin
            @(posedge mcu_clk);
            if (is_direct) mcu_direct_strobe   = 1'b1;
            else           mcu_inserted_strobe = 1'b1;
            @(posedge mcu_clk);
            mcu_direct_strobe   = 1'b0;
            mcu_inserted_strobe = 1'b0;
        end
    endtask

    initial begin
        for (i = 0; i < 2048; i = i + 1) captured_mem[i] = 8'hxx;

        repeat (4) @(posedge clk);
        rstn = 1;

        // INSERTED (size=1024, 2 full sectors) precedes DIRECT, matching
        // sdc.c's own real call order (#30's ticket note)
        mcu_inserted_size = FILE_SIZE;
        send_mcu_pulse(1'b0);

        mcu_direct_start_sector = 32'd100;   // matches ramdisk_test.hex's @C800 = 100*512
        send_mcu_pulse(1'b1);

        $display("  stimulus sent: INSERTED size=%0d, DIRECT start_sector=100", FILE_SIZE);
    end

    // watchdog -- generous: rung-1 estimate was ~60-100k clk cycles for a
    // 2-sector load at SD_SIMULATE=1, this gives 20x that before declaring
    // a real hang rather than a slow-but-working load
    initial begin
        #50000000;   // 50 ms of sim time
        $display("  FAIL: watchdog timeout, load_done never fired");
        errors = errors + 1;
        $display("============================================================");
        $display(" tb_rom_sdc_loader RESULT: FAIL (timeout)");
        $display("============================================================");
        $fatal(1, "tb_rom_sdc_loader timed out");
    end

    always @(posedge load_done) begin
        $display("  load_done fired: sectors_total=%0d writes_seen=%0d", sectors_total, writes_seen);

        if (writes_seen !== 1024) begin
            errors = errors + 1;
            $display("  FAIL: expected 1024 SDRAM writes, saw %0d", writes_seen);
        end else
            $display("  pass: 1024 SDRAM writes seen");

        if (header_skipped !== WANT_HDR || rom_sectors !== 16'd2) begin
            errors = errors + 1;
            $display("  FAIL: header_skipped=%0d rom_sectors=%0d, want %0d / 2",
                      header_skipped, rom_sectors, WANT_HDR);
        end else
            $display("  pass: header_skipped=%0d rom_sectors=%0d", header_skipped, rom_sectors);

        for (i = 0; i < 1024; i = i + 1) begin
            if (captured_mem[i] !== (i & 8'hff)) begin
                errors = errors + 1;
                $display("  FAIL byte %0d: got %02h want %02h", i, captured_mem[i], i & 8'hff);
            end
        end
        if (errors == 0)
            $display("  pass: all 1024 bytes landed at the right address with the right value");

        $display("============================================================");
        $display(" tb_rom_sdc_loader RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_rom_sdc_loader failed");
        $finish;
    end

endmodule
