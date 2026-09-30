// #31 round 7 -- THE COMBINED SEQUENCE this ticket's own refinement note
// (docs/PLAN.md, RESUME_HERE.md) called for before any hardware trial: boot
// from flash (unchanged, the safe power-on default), THEN an OSD-triggered
// SD reload overwrites the SAME SDRAM ROM region via rom_sdc_loader.v's own
// already-proven write-catcher (sim/tb_rom_sdc_loader.v: PASS, 0 errors),
// THEN confirm the CPU-facing rom_do actually serves the NEW bytes after
// the soft-reset window, not stale ones cached from the old ROM.
//
// Exercises, together for the first time, the three pieces
// rtl/pcehero_nano_top.v now wires (mirrored here EXACTLY, not re-derived --
// search that file for "sdc_want_write" / "sdc_soft_reset" / "cache_invalidate"
// to cross-check):
//   1. the ROM-channel arbiter between rom_loader.v and rom_sdc_loader_inst
//      (#31 round 21: internal to rom_loader.v itself now, a want/ack
//      handshake rather than an external mux over the shared
//      pce_sdram_bank2_client port)
//   2. rom_loader.v's new cache_invalidate input (clears line_valid/pf_valid
//      so the old ROM's cached bytes are never served after the reload)
//   3. the sdc_soft_reset stretch (this bench holds its own rom_a/rom_rd
//      driver off during that window, standing in for the real CPU being
//      held in pce_top's own RESET)
//
// Same real dependency chain as sim/tb_romload_bank2.v (rom_loader.v ->
// pce_sdram_bank2_client.v -> pce_sdram_bank2.v -> sim/sdram_model.v,
// against sim/flash_model.v holding the real game image) PLUS
// sim/tb_rom_sdc_loader.v's own chain (rom_sdc_loader.v -> the real
// vendored SD stack -> sim/vendor/sdModel.v, a real behavioural SD card).
// Kept SHORT (8192 bytes, not the full 256 KB) to keep total sim time
// reasonable -- the question here is END-TO-END CORRECTNESS of the reload
// sequence, not ROM-size scaling (already covered elsewhere).
//
// Build / run: sh sim/run_sdc_reload.sh
`timescale 1ns/1ps

module tb_sdc_reload;
    localparam SIZE = 8192;
    // #154: SKIP=1 (sh sim/run_sdc_reload.sh noflash) = no built-in game.
    // rom_loader never touches the flash, the CPU is held (no_cart_hold,
    // mirrored from rtl/pcehero_nano_top.v) until the first load_done, and
    // the only readback is the SD content.
`ifdef NOFLASH
    localparam SKIP = 1;
`else
    localparam SKIP = 0;
`endif

    reg clk_sys = 0, clk_ram = 0, mcu_clk = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz, matches the real build
    always #5.787  clk_ram = ~clk_ram;   // 86.4 MHz, 2:1
    always #17     mcu_clk = ~mcu_clk;   // ~29.4 MHz, deliberately not an
                                          // integer multiple of clk_sys --
                                          // same reasoning as
                                          // tb_rom_sdc_loader.v's own header

    localparam CLKEN_DIV = 6;
    reg [3:0] cke_cnt = 0;
    wire rom_clken = (cke_cnt == 0);
    always @(posedge clk_sys)
        cke_cnt <= (cke_cnt == CLKEN_DIV-1) ? 4'd0 : cke_cnt + 4'd1;

    // ---- rom_loader.v (flash-boot path; #31 round 21 gave it the new
    // sdc_want_write/sdc_write_addr/sdc_write_din/sdc_write_ack ports that
    // absorb the SD arbiter internally -- see that file's own header) ----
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

    rom_loader #(.ROM_BYTES(SIZE[23:0]), .WORD_WRITE(0), .SKIP_FLASH_COPY(SKIP)) loader (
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

    // #31 round 22: plain want/ack into sdc_write_bridge_inst below, which
    // drives this bench's OWN dedicated sdcw_* port into `engine`
    // (pce_sdram_bank2) -- mirrors rtl/pcehero_nano_top.v exactly (search
    // "sdc_write_bridge" there), not rom_loader.v.
    wire        sdc_want_write;
    wire [22:0] sdc_write_addr;
    wire [7:0]  sdc_write_din;
    wire        sdc_write_ack;

    wire        sdc_loading, sdc_load_done, sdc_ejected;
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
        // MCU-read path -- not this bench's job, tied inert (matches
        // tb_rom_sdc_loader.v's own reasoning)
        .mcu_read_req_toggle(1'b0), .mcu_read_sector(32'd0),
        .mcu_read_ready_toggle(), .mcu_buf_addr(9'd0), .mcu_buf_dout(),
        .sdc_want_write(sdc_want_write), .sdc_write_addr(sdc_write_addr),
        .sdc_write_din(sdc_write_din), .sdc_write_ack(sdc_write_ack),
        .loading(sdc_loading), .load_done(sdc_load_done), .ejected(sdc_ejected),
        .sectors_total(sdc_sectors_total), .sector_idx_out(sdc_sector_idx),
        .sd_card_stat(sdc_card_stat), .sd_card_type(sdc_card_type),
        .sd_card_ready(sdc_card_ready),

        .core_rw_want          (sdc_core_rw_want),
        .core_rw_lsector       (sdc_core_rw_lsector),
        .core_rw_reply_toggle  (sdc_core_rw_reply_toggle),
        .core_rw_reply_psector (sdc_core_rw_reply_psector),
        .core_rw_local_busy    ()
    );

    // #31 round 8: the core sequencer now triggers on INSERTED alone and
    // resolves every sector via CORE_RW -- DIRECT (still sent by this
    // testbench's own stimulus below, unchanged) no longer starts
    // anything by itself. Identity mapping (physical = logical) matches
    // this file's own fixture, genuinely contiguous at sector 0
    // (sim/vendor/testdata/ramdisk_reload_test.hex, @0000) -- the
    // fragmented-file case is sim/tb_rom_sdc_loader_corerw.v's own job.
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
        .ramdisk ("sim/vendor/testdata/ramdisk_reload_test.hex"),
        .log_file("sim/tb_sdc_reload_sdmodel.log")
    ) card (
        .sdClk(sd_sclk), .cmd(sd_cmd_net), .dat(sd_dat_bus)
    );

    // #31 round 22: the SD write-catcher's own dedicated path -- mirrors
    // rtl/pcehero_nano_top.v exactly (sdc_write_bridge_inst + a THIRD
    // pce_sdram_bank2_client instance, feeding `engine`'s own sdcw_* port
    // below), not an arbiter inside rom_loader.v or an external mux.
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

    // #154/#174 mirror of rtl/pcehero_nano_top.v's cart_ejected/cart_loaded.
    // osd_reset is driven straight on clk_sys here; its 2-FF sync from the
    // companion is tb_osd_reset.v's job.
    reg osd_reset = 1'b0;
    reg cart_ejected = 1'b0;
    always @(posedge clk_sys)
        if (sdc_load_done)    cart_ejected <= 1'b0;
        else if (sdc_ejected) cart_ejected <= 1'b1;
    reg cart_loaded = 1'b0;
    always @(posedge clk_sys)
        if (sdc_load_done)                  cart_loaded <= 1'b1;
        else if (osd_reset & cart_ejected)  cart_loaded <= 1'b0;
    wire no_cart_hold = SKIP & ~cart_loaded;
    wire cpu_held = loading | sdc_soft_reset | no_cart_hold | osd_reset;

    // #174: the OSD Reset action is a 10 ms level; 1000 clk_sys is enough
    // for the logic (it acts on the level, not its length)
    task pulse_osd_reset;
        begin
            @(posedge clk_sys); osd_reset = 1'b1;
            repeat (1000) @(posedge clk_sys);
            osd_reset = 1'b0;
            repeat (4) @(posedge clk_sys);
        end
    endtask
    task send_inserted(input [31:0] size);
        begin
            @(posedge mcu_clk);
            mcu_inserted_size   = size;
            mcu_inserted_strobe = 1'b1;
            @(posedge mcu_clk);
            mcu_inserted_strobe = 1'b0;
        end
    endtask

    // the flash must never be selected when SKIP=1
    reg flash_touched = 1'b0;
    always @(negedge mspi_cs) flash_touched = 1'b1;
    assign cache_invalidate = sdc_load_done;

    // ---- shared adapter + engine + real SDRAM model (SDRAM_BANK2
    // topology, matching the real build's own active config) ----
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

    flash_model #(.IMG("sim/game.hex"), .SIZE(SIZE)) flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );

    // ---- golden data: what the flash serves (real ROM's first SIZE
    // bytes), and what the SD reload should replace it with (byte ^ 0xA5,
    // sector-aligned at 0 -- sim/vendor/testdata/ramdisk_reload_test.hex,
    // a distinctive pattern, never a real ROM's bytes by construction) ----
    reg [7:0] golden_flash [0:SIZE-1];
    reg [7:0] golden_sd    [0:SIZE-1];
    integer   gi;
    initial $readmemh("sim/game.hex", golden_flash);
    initial for (gi = 0; gi < SIZE; gi = gi + 1) golden_sd[gi] = gi[7:0] ^ 8'hA5;

    integer errors = 0;

    task read_and_check;
        input        expect_sd;   // 0 = expect golden_flash, 1 = expect golden_sd
        input [255:0] label;
        integer bad, addr, got, want;
        begin
            bad = 0;
            for (addr = 0; addr < SIZE; addr = addr + 1) begin
                @(posedge clk_sys);
                rom_a  <= addr[21:0];
                rom_rd <= 1'b1;
                @(posedge clk_sys);
                while (!rom_rdy_ldr) @(posedge clk_sys);
                want = expect_sd ? golden_sd[addr] : golden_flash[addr];
                got  = rom_do;
                if (got !== want) begin
                    bad = bad + 1;
                    if (bad <= 8)
                        $display("  MISMATCH (%0s) addr %05h got %02h want %02h",
                                  label, addr, got, want);
                end
            end
            rom_rd <= 1'b0;
            $display("RESULT %0s mismatches=%0d (of %0d bytes)", label, bad, SIZE);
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
            $display(" tb_sdc_reload RESULT: FAIL (flash-boot timeout)");
            $display("============================================================");
            $fatal(1, "tb_sdc_reload failed");
        end
        $display("PASS  flash-boot copy finished after %0d cycles", i);

        if (SKIP) begin
            // 2'. no game yet: the CPU must stay held, flash never read
            repeat (100_000) @(posedge clk_sys);
            if (!cpu_held) begin
                $display("FAIL  CPU released with no cart loaded"); errors = errors + 1;
            end else $display("PASS  CPU held in reset with no cart (100000 cycles after loading dropped)");
            if (flash_touched) begin
                $display("FAIL  flash chip-select asserted with SKIP_FLASH_COPY=1"); errors = errors + 1;
            end else $display("PASS  flash never selected");
        end else begin
        // 2. pre-reload readback -- must match the FLASH image, proving the
        // arbiter is fully transparent when SD has never been active
        read_and_check(1'b0, "pre-reload (flash)");
        end

        // 3. OSD pick, mimicked exactly as sdc.v's own real output shape
        // (same order tb_rom_sdc_loader.v uses: INSERTED precedes DIRECT)
        @(posedge mcu_clk);
        mcu_inserted_size   = SIZE;
        mcu_inserted_strobe = 1'b1;
        @(posedge mcu_clk);
        mcu_inserted_strobe = 1'b0;
        @(posedge mcu_clk);
        mcu_direct_start_sector = 32'd0;
        mcu_direct_strobe       = 1'b1;
        @(posedge mcu_clk);
        mcu_direct_strobe = 1'b0;
        $display("  OSD pick sent: INSERTED size=%0d, DIRECT start_sector=0", SIZE);

        // 4. wait for the SD reload to actually finish writing SDRAM
        @(posedge sdc_load_done);
        $display("PASS  sdc_load_done fired, sectors_total=%0d", sdc_sectors_total);

        // 5. the CPU is held in its own soft-reset for this whole window in
        // the real design (pce_top's RESET) -- this bench has no real CPU,
        // so it simply does not touch rom_a/rom_rd until sdc_soft_reset
        // deasserts, the same discipline the real hardware enforces via
        // core_reset.
        // #154: two edges first -- load_done's rising edge is seen here
        // before sdc_soft_reset_active/cart_loaded have registered it, so
        // without this the loop fell straight through and never waited
        // out the window at all.
        repeat (2) @(posedge clk_sys);
        if (!sdc_soft_reset) begin
            $display("FAIL  sdc_soft_reset did not assert after load_done"); errors = errors + 1;
        end
        while (sdc_soft_reset) @(posedge clk_sys);
        if (cpu_held) begin
            $display("FAIL  CPU still held after load_done + soft reset"); errors = errors + 1;
        end else $display("PASS  CPU released after first load_done");
        $display("PASS  sdc_soft_reset window elapsed (%0d clk_sys cycles)", 18'h3ffff + 1);

        // 6. post-reload readback -- must now match the SD content, NOT the
        // stale flash-cached bytes -- the real point of this whole bench
        read_and_check(1'b1, "post-reload (sd)");

        if (SKIP) begin
            // 7. #174 (a): OSD Reset with the game still inserted restarts it
            pulse_osd_reset;
            if (cpu_held || !cart_loaded) begin
                $display("FAIL  Reset without 'No game' left the CPU held"); errors = errors + 1;
            end else $display("PASS  Reset without 'No game': CPU released, cart_loaded=1");

            // 8. #174 (b): 'No game' = INSERTED size 0. Game keeps running,
            // no load starts.
            send_inserted(32'd0);
            repeat (20_000) @(posedge clk_sys);
            if (!cart_ejected) begin
                $display("FAIL  size-0 INSERTED did not arm cart_ejected"); errors = errors + 1;
            end
            if (cpu_held || sdc_loading) begin
                $display("FAIL  'No game' alone stopped the game or started a load"); errors = errors + 1;
            end else $display("PASS  'No game' alone: game still running, no load started");

            // 9. #174 (c): then Reset unloads -> held, idle bars (no_cart_hold)
            pulse_osd_reset;
            repeat (100_000) @(posedge clk_sys);
            if (!no_cart_hold || !cpu_held) begin
                $display("FAIL  'No game' + Reset did not unload"); errors = errors + 1;
            end else $display("PASS  'No game' + Reset: cart_loaded=0, CPU held 100000 cycles after Reset");

            // 10. #174 (d): a new pick loads and runs again. Real firmware
            // (sdc.c:737, @workshop 2026-09-30) sends size 0 before size N
            // on every pick -- the bench does the same.
            send_inserted(32'd0);
            repeat (200) @(posedge mcu_clk);
            send_inserted(SIZE);
            @(posedge mcu_clk);   // DIRECT after INSERTED, as in step 3 --
            mcu_direct_start_sector = 32'd0;   // this bench has no MCU to
            mcu_direct_strobe       = 1'b1;    // answer CORE_RW
            @(posedge mcu_clk);
            mcu_direct_strobe = 1'b0;
            @(posedge sdc_load_done);
            repeat (2) @(posedge clk_sys);
            while (sdc_soft_reset) @(posedge clk_sys);
            if (cpu_held || cart_ejected) begin
                $display("FAIL  reload after unload did not release the CPU"); errors = errors + 1;
            end else $display("PASS  reload after unload: CPU released, cart_ejected cleared");
            read_and_check(1'b1, "after unload + reload (sd)");

            // 11. #174 (e): and Reset now restarts that game, not unload it
            pulse_osd_reset;
            if (cpu_held) begin
                $display("FAIL  Reset after reload unloaded the game"); errors = errors + 1;
            end else $display("PASS  Reset after reload restarts the game");
        end

        $display("----------------------------------------------------------");
        $display("  total errors : %0d", errors);
        $display("  %s", (errors == 0) ? "PASS -- flash boots, SD reload overwrites SDRAM, cache correctly invalidated, no stale bytes served" : "FAIL");
        $display("----------------------------------------------------------");
        if (SKIP && flash_touched) begin
            $display("FAIL  flash selected during run"); errors = errors + 1;
        end
        if (errors != 0) $fatal(1, "tb_sdc_reload failed");
        $finish;
    end

    // watchdog
    initial begin
        #800_000_000;   // 800 ms (#174: two loads in noflash) of sim time -- generous for a 16-sector
                         // (8192-byte) SD transfer plus the ~3ms soft-reset
                         // window plus two full SIZE-byte readback passes
        $display("FAIL: watchdog timeout");
        $display("============================================================");
        $display(" tb_sdc_reload RESULT: FAIL (timeout)");
        $display("============================================================");
        $fatal(1, "tb_sdc_reload timed out");
    end
endmodule
