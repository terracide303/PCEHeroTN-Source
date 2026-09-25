// #31 round 8 -- CLOSES(sim): the NEW CORE_RW sector-request path,
// rtl/rom_sdc_loader.v's own core sequencer (S_RW_REQ), against a real
// behavioural SD card (sim/vendor/sdModel.v) whose file is DELIBERATELY
// FRAGMENTED -- the exact real-world case DIRECT-only silently failed on
// (see that sequencer's own header comment, and docs/RESUME_HERE.md for
// the real hardware report that found it: "i can select the game but
// there is no way to reset it so it runs the game").
//
// sim/vendor/testdata/ramdisk_corerw_test.hex plants 4 logical sectors at
// DELIBERATELY SCATTERED, OUT-OF-ORDER physical sectors (0->1000, 1->2001,
// 2->1002, 3->2003) -- proves the logical-to-physical redirection is
// genuinely honoured, not a coincidence of physical==logical. Each
// sector's own bytes are tagged with which LOGICAL sector they came from
// (byte[i] = (logical*16+i)&0xff), so a mismatch is traceable at a glance.
//
// The MCU side of CORE_RW is NOT re-simulated at the SPI byte level here
// (that framing lives in source/fpga_companion/sdc_mcu_read.v, a separate
// concern -- see that file's own header) -- this drives rom_sdc_loader.v's
// core_rw_want/core_rw_lsector/core_rw_reply_toggle/core_rw_reply_psector
// ports directly, the same internal signals sdc_mcu_read.v produces and
// consumes on real hardware, with a real (non-zero, non-instant) polling
// delay standing in for the MCU's own real main-loop latency.
//
// Build / run: sh sim/run_rom_sdc_loader_corerw.sh
`timescale 1ns/1ps

module tb_rom_sdc_loader_corerw;

    reg clk = 0;
    reg mcu_clk = 0;
    reg rstn = 0;

    always #11.5 clk     = ~clk;     // ~43.5 MHz, matches real clk_sys's bucket
    always #17   mcu_clk = ~mcu_clk; // ~29.4 MHz, deliberately not a clean
                                      // multiple of clk's period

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
    // own S_SDCWRITE/S_SDCWRITE2) ----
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
    wire [15:0] sectors_total, sector_idx_out;
    wire [3:0]  sd_card_stat;
    wire [1:0]  sd_card_type;

    // ---- CORE_RW signals (direct, no SPI-byte framing here -- see header) ----
    wire        core_rw_want;
    wire [31:0] core_rw_lsector;
    reg         core_rw_reply_toggle  = 1'b0;
    reg  [31:0] core_rw_reply_psector = 32'd0;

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
        // sim/tb_sdc_mcu_read.v), tied inert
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
        .sd_card_stat   (sd_card_stat),
        .sd_card_type   (sd_card_type),

        .core_rw_want          (core_rw_want),
        .core_rw_lsector       (core_rw_lsector),
        .core_rw_reply_toggle  (core_rw_reply_toggle),
        .core_rw_reply_psector (core_rw_reply_psector),
        .core_rw_local_busy    ()
    );

    sdModel #(
        .ramdisk  ("sim/vendor/testdata/ramdisk_corerw_test.hex"),
        .log_file ("sim/rom_sdc_loader_corerw_sdmodel.log")
    ) card (
        .sdClk (sd_sclk),
        .cmd   (sd_cmd_net),
        .dat   (sd_dat_bus)
    );

    // ---- behavioural MCU-side CORE_RW responder ----
    // Deliberately scattered, out-of-order physical mapping -- a real
    // fragmented file, not physical==logical (which would prove nothing).
    // Real, non-zero polling latency (200 clk cycles) stands in for the
    // MCU's own real main-loop round trip -- this module must not assume
    // an instant reply.
    integer requests_seen = 0;
    reg [31:0] last_lsector_seen = 32'hffffffff;
    always @(posedge core_rw_want) begin
        requests_seen = requests_seen + 1;
        last_lsector_seen = core_rw_lsector;
        repeat (200) @(posedge clk);
        case (core_rw_lsector)
            32'd0: core_rw_reply_psector = 32'd1000;
            32'd1: core_rw_reply_psector = 32'd2001;
            32'd2: core_rw_reply_psector = 32'd1002;
            32'd3: core_rw_reply_psector = 32'd2003;
            default: begin
                $display("  FAIL: unexpected logical sector requested: %0d", core_rw_lsector);
                core_rw_reply_psector = 32'hdeadbeef;
            end
        endcase
        @(posedge clk);
        core_rw_reply_toggle = ~core_rw_reply_toggle;
    end

    integer errors = 0;
    integer i, logical, byte_i, addr;

    task send_mcu_pulse;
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

        // INSERTED only -- deliberately NO DIRECT this time. The whole
        // point of round 8 is that loading must start and finish without
        // it, proving DIRECT is no longer load-bearing.
        mcu_inserted_size = 32'd2048;   // 4 sectors, sector-aligned
        send_mcu_pulse(1'b0);

        $display("  stimulus sent: INSERTED size=2048 (NO DIRECT sent this round)");
    end

    // watchdog -- generous: 4 real SD sector reads plus 4x the MCU's own
    // (simulated) polling latency comfortably fit in this
    initial begin
        #200000000;   // 200 ms of sim time
        $display("  FAIL: watchdog timeout, load_done never fired");
        errors = errors + 1;
        $display("============================================================");
        $display(" tb_rom_sdc_loader_corerw RESULT: FAIL (timeout)");
        $display("============================================================");
        $fatal(1, "tb_rom_sdc_loader_corerw timed out");
    end

    always @(posedge load_done) begin
        $display("  load_done fired: sectors_total=%0d writes_seen=%0d requests_seen=%0d",
                  sectors_total, writes_seen, requests_seen);

        if (writes_seen !== 2048) begin
            errors = errors + 1;
            $display("  FAIL: expected 2048 SDRAM writes, saw %0d", writes_seen);
        end else
            $display("  pass: 2048 SDRAM writes seen");

        if (requests_seen !== 4) begin
            errors = errors + 1;
            $display("  FAIL: expected exactly 4 CORE_RW requests (one per logical sector), saw %0d", requests_seen);
        end else
            $display("  pass: exactly 4 CORE_RW requests seen, one per logical sector");

        for (logical = 0; logical < 4; logical = logical + 1) begin
            for (byte_i = 0; byte_i < 512; byte_i = byte_i + 1) begin
                addr = logical*512 + byte_i;
                if (captured_mem[addr] !== ((logical*16 + byte_i) & 8'hff)) begin
                    errors = errors + 1;
                    if (errors <= 12)
                        $display("  FAIL SDRAM byte %0d (logical sector %0d): got %02h want %02h",
                                  addr, logical, captured_mem[addr], (logical*16+byte_i)&8'hff);
                end
            end
        end
        if (errors == 0)
            $display("  pass: all 2048 bytes landed at the right SDRAM address with the right value, sourced from deliberately SCATTERED physical sectors (1000, 2001, 1002, 2003) -- the fragmented-file case proven end to end");

        $display("============================================================");
        $display(" tb_rom_sdc_loader_corerw RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_rom_sdc_loader_corerw failed");
        $finish;
    end

endmodule
