// #31 round 22 diagnosis -- TAIL-END variant of sim/tb_sdc_reload_bonk.v.
// That bench's own SD_SIZE=65536 (PREFIX, bytes 0..65535) first pass came
// back 0 mismatches; a full-file (393216-byte) run was launched as a
// follow-up but is genuinely hours long (real bit-level SD protocol sim,
// see RESUME_HERE.md's own infrastructure-lesson entry) and left running
// unattended. This bench gets EXTRA coverage cheaply in the meantime: it
// uses rom_sdc_loader.v's own DIRECT start_sector to jump straight to the
// LAST 128 sectors (65536 bytes, sectors 640-767) of Bonk's real file,
// skipping the slow, already-covered-by-the-full-run middle entirely --
// same per-sector transfer cost as the original 65536-byte prefix test,
// but exercising the FILE'S END instead of its beginning. Two prefix/
// suffix passes at the SAME cost as one is real, cheap extra coverage,
// not a substitute for the full-file confirmation still running.
//
// ADDRESS MAPPING, important and easy to get backwards: DIRECT mode's
// start_sector selects which PHYSICAL sd-card sector supplies the FIRST
// byte, but the SDRAM destination address always starts at 0 regardless
// -- rom_sdc_loader.v has no notion of "this file's own logical offset",
// it just receives however many bytes INSERTED's own size said and writes
// them sequentially from SDRAM_BASE. So this bench's own golden reference
// must be OFFSET into bonk.hex by SD_START_SECTOR*512, not read fresh
// from byte 0 -- see bonk_full/golden lookup below.
//
// Build / run: sh sim/run_sdc_reload_bonk_tail.sh
`timescale 1ns/1ps

module tb_sdc_reload_bonk_tail;
    localparam FLASH_SIZE      = 8192;    // unrelated placeholder flash-boot content
    localparam SD_START_SECTOR = 640;     // sector 640*512 = byte 327680 into the real file
    localparam SD_SIZE         = 65536;   // last 128 sectors (327680..393215)

    reg clk_sys = 0, clk_ram = 0, mcu_clk = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz, matches the real build
    always #5.787  clk_ram = ~clk_ram;   // 86.4 MHz, 2:1
    always #17     mcu_clk = ~mcu_clk;   // ~29.4 MHz, deliberately not an
                                          // integer multiple of clk_sys

    localparam CLKEN_DIV = 6;
    reg [3:0] cke_cnt = 0;
    wire rom_clken = (cke_cnt == 0);
    always @(posedge clk_sys)
        cke_cnt <= (cke_cnt == CLKEN_DIV-1) ? 4'd0 : cke_cnt + 4'd1;

    // ---- rom_loader.v (flash-boot placeholder path) ----
    wire        mspi_sclk, mspi_cs, mspi_mosi, mspi_miso;
    wire [22:0] ldr_ram_addr;
    wire [7:0]  ldr_ram_din;
    wire        ldr_ram_req, ldr_ram_write;
    wire [15:0] ldr_din16;
    wire        ldr_wword;
    wire [7:0]  ram_dout;
    wire [31:0] ram_dout_w, ram_dout_w2;
    wire        ram_busy;
    wire        loading, rom_ok, sdram_ok, mem_ready;
    wire [7:0]  rom_do;
    wire        rom_rdy_ldr, rom_hit;
    wire        cache_invalidate;

    reg  [21:0] rom_a  = 0;
    reg         rom_rd = 0;

    rom_loader #(.ROM_BYTES(FLASH_SIZE[23:0]), .WORD_WRITE(0)) loader (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ldr_ram_addr), .ram_din(ldr_ram_din),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .ram_req(ldr_ram_req), .ram_write(ldr_ram_write),
        .ram_dout(ram_dout), .ram_dout_w(ram_dout_w), .ram_dout_w2(ram_dout_w2),
        .ram_busy(ram_busy),
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken),
        .cache_invalidate(cache_invalidate),
        .rom_do(rom_do), .rom_rdy(rom_rdy_ldr), .rom_hit(rom_hit),
        .loading(loading), .rom_ok(rom_ok), .sdram_ok(sdram_ok)
    );

    // ---- rom_sdc_loader.v (SD reload path) ----
    reg        mcu_direct_strobe = 0;
    reg [31:0] mcu_direct_start_sector = 0;
    reg        mcu_inserted_strobe = 0;
    reg [31:0] mcu_inserted_size = 0;

    wire        sd_sclk, sd_cmd_net;
    wire [3:0]  sd_dat_bus;

    wire        sdc_want_write;
    wire [22:0] sdc_write_addr;
    wire [7:0]  sdc_write_din;
    wire        sdc_write_ack;

    wire        sdc_loading, sdc_load_done;
    wire [15:0] sdc_sectors_total, sdc_sector_idx;
    wire [3:0]  sdc_card_stat;
    wire [1:0]  sdc_card_type;
    wire        sdc_card_ready;

    rom_sdc_loader #(
        .SDRAM_BASE (23'h000000),
        .SD_CLK_DIV (3'd2),
        .SD_SIMULATE(1)
    ) sdc (
        .clk(clk_sys), .rstn(rstn), .mcu_clk(mcu_clk),
        .sd_sclk(sd_sclk), .sd_cmd(sd_cmd_net),
        .sd_dat0(sd_dat_bus[0]), .sd_dat1(sd_dat_bus[1]),
        .sd_dat2(sd_dat_bus[2]), .sd_dat3(sd_dat_bus[3]),
        .mcu_direct_strobe(mcu_direct_strobe),
        .mcu_direct_start_sector(mcu_direct_start_sector),
        .mcu_inserted_strobe(mcu_inserted_strobe),
        .mcu_inserted_size(mcu_inserted_size),
        .mcu_read_req_toggle(1'b0), .mcu_read_sector(32'd0),
        .mcu_read_ready_toggle(), .mcu_buf_addr(9'd0), .mcu_buf_dout(),
        .sdc_want_write(sdc_want_write), .sdc_write_addr(sdc_write_addr),
        .sdc_write_din(sdc_write_din), .sdc_write_ack(sdc_write_ack),
        .loading(sdc_loading), .load_done(sdc_load_done),
        .sectors_total(sdc_sectors_total), .sector_idx_out(sdc_sector_idx),
        .sd_card_stat(sdc_card_stat), .sd_card_type(sdc_card_type),
        .sd_card_ready(sdc_card_ready),

        .core_rw_want          (sdc_core_rw_want),
        .core_rw_lsector       (sdc_core_rw_lsector),
        .core_rw_reply_toggle  (sdc_core_rw_reply_toggle),
        .core_rw_reply_psector (sdc_core_rw_reply_psector),
        .core_rw_local_busy    ()
    );

    // identity mapping (physical = logical), matches this fixture --
    // bonk.hex is genuinely contiguous from sector 0.
    wire        sdc_core_rw_want;
    wire [31:0] sdc_core_rw_lsector;
    reg         sdc_core_rw_reply_toggle  = 1'b0;
    reg  [31:0] sdc_core_rw_reply_psector = 32'd0;
    always @(posedge sdc_core_rw_want) begin
        repeat (200) @(posedge clk_sys);
        sdc_core_rw_reply_psector = sdc_core_rw_lsector;
        @(posedge clk_sys);
        sdc_core_rw_reply_toggle = ~sdc_core_rw_reply_toggle;
    end

    sdModel #(
        .ramdisk ("sim/vendor/testdata/bonk.hex"),
        .log_file("sim/tb_sdc_reload_bonk_sdmodel.log")
    ) card (
        .sdClk(sd_sclk), .cmd(sd_cmd_net), .dat(sd_dat_bus)
    );

    // ---- the SD write-catcher's own dedicated path (#31 round 22) ----
    wire [22:0] sdcw_ram_addr;
    wire [7:0]  sdcw_ram_din;
    wire        sdcw_ram_req, sdcw_ram_busy;
    wire [18:0] sdcw_b2_addr;
    wire [31:0] sdcw_b2_din;
    wire [3:0]  sdcw_b2_dqm;
    wire        sdcw_b2_req, sdcw_b2_ack;

    sdc_write_bridge sdc_write_bridge_inst (
        .clk(clk_sys), .rstn(rstn),
        .sdc_want_write(sdc_want_write), .sdc_write_addr(sdc_write_addr),
        .sdc_write_din(sdc_write_din), .sdc_write_ack(sdc_write_ack),
        .ram_addr(sdcw_ram_addr), .ram_din(sdcw_ram_din),
        .ram_req(sdcw_ram_req), .ram_busy(sdcw_ram_busy)
    );

    pce_sdram_bank2_client #(.ENABLE_CACHE(0), .WIDE_LINE(0)) sdcw_client (
        .clk(clk_sys), .rstn(rstn),
        .ram_din16(16'd0), .ram_wword(1'b0),
        .ram_din(sdcw_ram_din), .ram_req(sdcw_ram_req), .ram_write(1'b1),
        .ram_addr(sdcw_ram_addr),
        .ram_dout(), .ram_dout_w(), .ram_dout_w2(),
        .ram_busy(sdcw_ram_busy),
        .b2_addr(sdcw_b2_addr), .b2_din(sdcw_b2_din),
        .b2_dout(32'd0), .b2_dout2(32'd0),
        .b2_dqm(sdcw_b2_dqm), .b2_req(sdcw_b2_req), .b2_we(),
        .b2_ack(sdcw_b2_ack)
    );

    reg [17:0] sdc_soft_reset_cnt    = 18'd0;
    reg        sdc_soft_reset_active = 1'b0;
    always @(posedge clk_sys) begin
        if (sdc_load_done) begin
            sdc_soft_reset_active <= 1'b1;
            sdc_soft_reset_cnt    <= 18'd0;
        end else if (sdc_soft_reset_active) begin
            if (&sdc_soft_reset_cnt) sdc_soft_reset_active <= 1'b0;
            else                     sdc_soft_reset_cnt    <= sdc_soft_reset_cnt + 1'b1;
        end
    end
    wire sdc_soft_reset = sdc_soft_reset_active;
    assign cache_invalidate = sdc_load_done;

    // ---- shared adapter + engine + real SDRAM model ----
    wire [18:0] b2_addr;
    wire [31:0] b2_din, b2_dout, b2_dout2;
    wire [3:0]  b2_dqm;
    wire        b2_req, b2_we, b2_ack;

    pce_sdram_bank2_client #(.ENABLE_CACHE(0), .WIDE_LINE(1)) adapter (
        .clk(clk_sys), .rstn(rstn),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .ram_din(ldr_ram_din), .ram_req(ldr_ram_req), .ram_write(ldr_ram_write),
        .ram_addr(ldr_ram_addr), .ram_dout(ram_dout), .ram_dout_w(ram_dout_w),
        .ram_dout_w2(ram_dout_w2),
        .ram_busy(ram_busy),
        .b2_addr(b2_addr), .b2_din(b2_din), .b2_dout(b2_dout), .b2_dout2(b2_dout2),
        .b2_dqm(b2_dqm), .b2_req(b2_req), .b2_we(b2_we), .b2_ack(b2_ack)
    );

    wire [18:0] wram_addr_idle = 19'd0;
    wire [31:0] wram_din_idle  = 32'd0;
    wire [3:0]  wram_dqm_idle  = 4'hF;

    wire        sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr;
    wire [1:0]  sdram_ba;
    wire [3:0]  sdram_dqm;
    wire [31:0] sdram_dq;

    pce_sdram_bank2 #(.RAM_CLOCK_SPEED(86_400_000)) engine (
        .clk(clk_ram), .reset_n(rstn), .ready(mem_ready),
        .rom_addr(b2_addr), .rom_din(b2_din), .rom_dout(b2_dout),
        .rom_dout2(b2_dout2),
        .rom_dqm(b2_dqm), .rom_req(b2_req), .rom_we(b2_we), .rom_ack(b2_ack),
        .sdcw_addr(sdcw_b2_addr), .sdcw_din(sdcw_b2_din), .sdcw_dqm(sdcw_b2_dqm),
        .sdcw_req(sdcw_b2_req), .sdcw_ack(sdcw_b2_ack),
        .wram_addr(wram_addr_idle), .wram_din(wram_din_idle), .wram_dout(),
        .wram_dqm(wram_dqm_idle), .wram_req(1'b0), .wram_we(1'b0), .wram_ack(),
        .sd_data(sdram_dq), .sd_addr(sdram_addr), .sd_dqm(sdram_dqm),
        .sd_ba(sdram_ba), .sd_cke(sdram_cke), .sd_cs(sdram_cs_n),
        .sd_we(sdram_wen_n), .sd_ras(sdram_ras_n), .sd_cas(sdram_cas_n)
    );

    sdram_model #(.BURST_LEN(2)) mem (
        .clk(clk_ram), .dq(sdram_dq), .addr(sdram_addr), .dqm(sdram_dqm),
        .ba(sdram_ba), .cs_n(sdram_cs_n), .ras_n(sdram_ras_n),
        .cas_n(sdram_cas_n), .we_n(sdram_wen_n)
    );

    flash_model #(.IMG("sim/game.hex"), .SIZE(FLASH_SIZE)) flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );

    // ---- golden data: flash serves R-Type's own first FLASH_SIZE bytes
    // (an unrelated placeholder -- proves the arbiter is transparent
    // before any SD activity); the SD reload should replace SDRAM with
    // Bonk's own REAL first SD_SIZE bytes, read from the SAME hex file
    // the SD card model itself serves -- a real, non-synthetic golden
    // reference for the first time in this ticket's own testbenches.
    reg [7:0] golden_flash [0:FLASH_SIZE-1];
    // The FULL file, not just the tail slice -- $readmemh always reads a
    // plain (non-@-addressed) hex file from its own line 0, so there is no
    // way to make it skip straight to byte SD_START_SECTOR*512. Loading
    // the whole 393216 bytes and indexing with an offset is simpler and
    // cheap (384 KB) than generating a second, sliced hex file.
    reg [7:0] bonk_full  [0:393215];
    initial $readmemh("sim/game.hex", golden_flash);
    initial $readmemh("sim/vendor/testdata/bonk.hex", bonk_full);

    // Progress heartbeat for the SD-transfer phase itself, real wall-clock
    // visibility for a long run.
    reg [15:0] dbg_sector_idx_prev = 16'hFFFF;
    always @(posedge clk_sys) begin
        if (sdc_sector_idx !== dbg_sector_idx_prev) begin
            dbg_sector_idx_prev <= sdc_sector_idx;
            if (sdc_sector_idx[5:0] == 6'd0)
                $display("  heartbeat (sd-transfer) sector=%0d/%0d t=%0t",
                          sdc_sector_idx, sdc_sectors_total, $time);
        end
    end

    integer errors = 0;

    task read_and_check;
        input        expect_sd;   // 0 = expect golden_flash, 1 = expect golden_sd
        input [255:0] label;
        integer bad, addr, got, want, n;
        begin
            n   = expect_sd ? SD_SIZE : FLASH_SIZE;
            bad = 0;
            for (addr = 0; addr < n; addr = addr + 1) begin
                @(posedge clk_sys);
                rom_a  <= addr[21:0];
                rom_rd <= 1'b1;
                @(posedge clk_sys);
                while (!rom_rdy_ldr) @(posedge clk_sys);
                want = expect_sd ? bonk_full[SD_START_SECTOR*512 + addr] : golden_flash[addr];
                got  = rom_do;
                if (got !== want) begin
                    bad = bad + 1;
                    if (bad <= 16)
                        $display("  MISMATCH (%0s) addr %05h got %02h want %02h",
                                  label, addr, got, want);
                end
                // Progress heartbeat, real wall-clock visibility for a long
                // run -- correlate against the log file's own mtime rather
                // than waiting blind for the final RESULT line.
                if (addr[13:0] == 14'd0 && addr != 0)
                    $display("  heartbeat (%0s) addr=%0d/%0d t=%0t", label, addr, n, $time);
            end
            rom_rd <= 1'b0;
            $display("RESULT %0s mismatches=%0d (of %0d bytes)", label, bad, n);
            errors = errors + bad;
        end
    endtask

    integer i;
    initial begin
        repeat (20) @(posedge clk_sys);
        rstn = 1;

        // 1. flash-boot, exactly as every other boot in this project
        i = 0;
        while (loading && i < 40_000_000) begin @(posedge clk_sys); i = i + 1; end
        if (loading) begin
            $display("FAIL  flash-boot loader never finished");
            errors = errors + 1;
            $display("============================================================");
            $display(" tb_sdc_reload_bonk_tail RESULT: FAIL (flash-boot timeout)");
            $display("============================================================");
            $fatal(1, "tb_sdc_reload_bonk_tail failed");
        end
        $display("PASS  flash-boot copy finished after %0d cycles", i);

        // 2. pre-reload readback -- must match the FLASH image
        read_and_check(1'b0, "pre-reload (flash)");

        // 3. OSD pick, real Bonk size this time -- DIRECT starts at
        // SD_START_SECTOR, the file's own TAIL, not sector 0
        @(posedge mcu_clk);
        mcu_inserted_size   = SD_SIZE;
        mcu_inserted_strobe = 1'b1;
        @(posedge mcu_clk);
        mcu_inserted_strobe = 1'b0;
        @(posedge mcu_clk);
        mcu_direct_start_sector = SD_START_SECTOR;
        mcu_direct_strobe       = 1'b1;
        @(posedge mcu_clk);
        mcu_direct_strobe = 1'b0;
        $display("  OSD pick sent: INSERTED size=%0d (Bonk's Adventure, TAIL slice), DIRECT start_sector=%0d", SD_SIZE, SD_START_SECTOR);

        // 4. wait for the SD reload to actually finish writing SDRAM
        @(posedge sdc_load_done);
        $display("PASS  sdc_load_done fired, sectors_total=%0d", sdc_sectors_total);

        // 5. CPU held idle during the soft-reset window, same as the real design
        while (sdc_soft_reset) @(posedge clk_sys);
        $display("PASS  sdc_soft_reset window elapsed (%0d clk_sys cycles)", 18'h3ffff + 1);

        // 6. post-reload readback -- must now match Bonk's REAL tail content
        read_and_check(1'b1, "post-reload (bonk, tail slice, real content)");

        $display("----------------------------------------------------------");
        $display("  total errors : %0d", errors);
        $display("  %s", (errors == 0) ? "PASS -- Bonk's real tail content lands in SDRAM byte-for-byte, no corruption at the digital-logic level" : "FAIL -- real bug in the write/arbitration path, not just an analog timing artifact");
        $display("----------------------------------------------------------");
        if (errors != 0) $fatal(1, "tb_sdc_reload_bonk_tail failed");
        $finish;
    end

    // watchdog -- same 65536-byte transfer cost as the original prefix
    // test (which completed comfortably inside 4s of sim time).
    initial begin
        #4_000_000_000;
        $display("FAIL: watchdog timeout");
        $display("============================================================");
        $display(" tb_sdc_reload_bonk_tail RESULT: FAIL (timeout)");
        $display("============================================================");
        $fatal(1, "tb_sdc_reload_bonk_tail timed out");
    end
endmodule
