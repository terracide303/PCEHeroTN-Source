// **The CPU work-RAM path, on the NEW engine — at real HuC6280 bus cadence.** (#112)
//
// Same question sim/tb_wram.v already answered for wram_sdram.v + rom_loader.v
// against pce_sdram_ctrl.v + sdram.sv on ONE shared, muxed port ("EVERY BYTE THE
// CPU WRITES TO WORK RAM READS BACK", including back-to-back runs and
// same-address RMW, the #103 misses), asked again against the real
// replacement: wram_sdram.v (UNCHANGED) and rom_loader.v (UNCHANGED), each
// through its OWN rtl/pce_sdram_bank2_client.v adapter instance, into
// rtl/pce_sdram_bank2.v's two independent client ports -- NO shared-port mux
// at all this time, because that mux (and the queueing it caused) is exactly
// what #112 removes. sim/tb_romload_bank2.v already proved the ROM half of
// this same adapter (262144/262144 clean); this is the WRAM half, at the same
// real CPU cadence tb_wram.v was rebuilt to use (#103's own lesson: a
// synthetic access with gaps between strobes is not the variable under test --
// the HuC6280 holds EXT_RAM_RD/WR continuously across back-to-back work-RAM
// cycles).
//
// The modelled HuC6280 memory-cycle engine, the scripted op stream (isolated
// ROM fetches, back-to-back WRITE/READ sweeps, tight write/read-after-write
// pairs, same-address RMW, zero-page/stack hammer, randomised full-range
// traffic) and the scoreboard are lifted from sim/tb_wram.v essentially
// unchanged -- only the DUT-side plumbing (two adapters + the new engine,
// no shared-port mux, no video_ce/dot strobe -- pce_sdram_bank2.v has no sync
// input) is different. WREL_LEGACY is kept so this bench can still reproduce
// #104's jam as a negative control on the new engine too, not just the old
// one.
//
// Build / run:  sh sim/run_wram_bank2.sh
`timescale 1ns/1ps
// #227: `define CL3 runs the engine + model at CAS latency 3 (and, in the
// clk_sys benches, clk_ram at 129.6 MHz / 3:1). Default = CL2, as shipped.
`ifdef CL3
  `define B2_CL 3
`else
  `define B2_CL 2
`endif

module tb_wram_bank2;
    // 1 => DUT keeps the #103 pre-fix W_REL exit (release on the strobes
    // dropping). Sim negative control only; the shipped build never sets it.
    parameter WREL_LEGACY = 0;
    // #127: the WRAM adapter's cache line count, 1/2/4. Default 1 = #126's
    // original one-line cache -- THIS is the control: run once at 1, once at
    // 4, same RTL, same script, only this parameter changed, and diff the
    // K_RBOUNCE accumulator (see build_stream) between the two runs.
    parameter WRAM_CACHE_LINES = 1;

    localparam [23:0] ROM_BYTES = 24'h000800;   // 2 KB, so the flash copy is quick
    localparam [21:0] EXT_BASE  = 22'h1C0000;   // pce_top_extram EXT_RAM_A for $F8-$FB

    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574   clk_sys = ~clk_sys;   // 43.2 MHz, unchanged
    // #227: was 129.6 at CL2 -- stale since #130 reverted the board to 86.4.
`ifdef CL3
    always #3.858025 clk_ram = ~clk_ram;  // #227: 129.6 MHz, 3:1, CL3
    `define B2_HZ 129_600_000
`else
    always #5.787  clk_ram = ~clk_ram;    // 86.4 MHz, 2:1 -- the shipped build
    `define B2_HZ 86_400_000
`endif

    // ---- flash + reference image ---------------------------------------
    wire mspi_sclk, mspi_cs, mspi_mosi, mspi_miso;
    reg [7:0] img_ref [0:262143];
    initial $readmemh("sim/game.hex", img_ref);

    flash_model #(.SIZE(262144)) flash (
        .sclk(mspi_sclk), .cs_n(mspi_cs), .mosi(mspi_mosi), .miso(mspi_miso)
    );

    // ---- rom_loader (real ROM client, its OWN adapter/port now) --------
    wire [22:0] ldr_addr;  wire [7:0] ldr_din;  wire [15:0] ldr_din16;
    wire        ldr_req, ldr_write, ldr_wword;
    wire        loading, rom_ok, sdram_ok, mem_ready;
    wire [7:0]  rom_do;  wire rom_rdy_ldr, rom_hit;
    reg  [21:0] rom_a = 0;  reg rom_rd = 0;
    wire [7:0]  ldr_ram_dout;  wire [31:0] ldr_ram_dout_w;  wire ldr_ram_busy;
    wire [31:0] ldr_ram_dout_w2;  // #227: #wideline

    reg [3:0] cke = 0;
    wire rom_clken = (cke == 0);
    always @(posedge clk_sys) cke <= (cke == 5) ? 4'd0 : cke + 4'd1;

    rom_loader #(.ROM_BYTES(ROM_BYTES), .WORD_WRITE(1)) ldr (
        .clk(clk_sys), .rstn(rstn), .mem_ready(mem_ready),
        .mspi_sclk(mspi_sclk), .mspi_cs(mspi_cs),
        .mspi_mosi(mspi_mosi), .mspi_miso(mspi_miso),
        .ram_addr(ldr_addr), .ram_din(ldr_din), .ram_din16(ldr_din16),
        .ram_wword(ldr_wword), .ram_req(ldr_req), .ram_write(ldr_write),
        .ram_dout(ldr_ram_dout), .ram_dout_w(ldr_ram_dout_w), .ram_busy(ldr_ram_busy),
        .ram_dout_w2(ldr_ram_dout_w2),  // #227: #wideline
        // #31 round 22: rom_loader.v no longer has an SD-write port at all
        // (moved to its own dedicated pce_sdram_bank2.v port, see
        // rtl/sdc_write_bridge.v) -- nothing to tie off here any more.
        .rom_a(rom_a), .rom_rd(rom_rd), .rom_clken(rom_clken), .cache_invalidate(1'b0),
        .rom_do(rom_do), .rom_rdy(rom_rdy_ldr), .rom_hit(rom_hit),
        .loading(loading), .rom_ok(rom_ok), .sdram_ok(sdram_ok)
    );

    wire [18:0] rom_b2_addr; wire [31:0] rom_b2_din; wire [31:0] rom_b2_dout;
    wire [3:0]  rom_b2_dqm;  wire rom_b2_req, rom_b2_we, rom_b2_ack;
    wire [31:0] rom_b2_dout2;  // #227: #wideline was never carried into this bench

    // #126: match the real top -- ROM cache OFF (rom_loader has its own).
    // #227: WIDE_LINE(1) as in pcehero_nano_top.v's rom_client.
    pce_sdram_bank2_client #(.ENABLE_CACHE(0), .WIDE_LINE(1)) rom_adapter (
        .clk(clk_sys), .rstn(rstn),
        .ram_din16(ldr_din16), .ram_wword(ldr_wword),
        .ram_din(ldr_din), .ram_req(ldr_req), .ram_write(ldr_write),
        .ram_addr(ldr_addr), .ram_dout(ldr_ram_dout), .ram_dout_w(ldr_ram_dout_w),
        .ram_busy(ldr_ram_busy),
        .b2_addr(rom_b2_addr), .b2_din(rom_b2_din), .b2_dout(rom_b2_dout),
        .b2_dout2(rom_b2_dout2), .ram_dout_w2(ldr_ram_dout_w2),
        .b2_dqm(rom_b2_dqm), .b2_req(rom_b2_req), .b2_we(rom_b2_we), .b2_ack(rom_b2_ack)
    );

    // ---- work-RAM client: THE DUT, its OWN adapter/port ----------------
    wire        wc_active, wram_rdy;
    wire [22:0] wc_addr;   wire [7:0] wc_din;   wire [7:0] ext_di;
    wire        wc_req, wc_write;
    wire [7:0]  wc_ram_dout; wire wc_ram_busy;
    reg         ext_ce = 0, ext_rd = 0, ext_wr = 0;
    reg  [21:0] ext_a  = 0;
    reg  [7:0]  ext_do = 0;
    reg         cpu_ce = 0;              // modelled HuC6280 CE pulse -> DUT

    wram_sdram #(.WREL_LEGACY(WREL_LEGACY)) wdut (
        .clk(clk_sys), .rstn(rstn), .loading(loading), .mem_ready(mem_ready),
        .ext_ce(ext_ce), .ext_rd(ext_rd), .ext_wr(ext_wr),
        .ext_a(ext_a), .ext_do(ext_do), .ext_di(ext_di),
        .cpu_ce(cpu_ce), .wram_rdy(wram_rdy),
        .ram_addr(wc_addr), .ram_din(wc_din), .ram_req(wc_req),
        .ram_write(wc_write), .ram_dout(wc_ram_dout), .ram_busy(wc_ram_busy),
        .active(wc_active)
    );

    wire [18:0] wram_b2_addr; wire [31:0] wram_b2_din; wire [31:0] wram_b2_dout;
    wire [3:0]  wram_b2_dqm;  wire wram_b2_req, wram_b2_we, wram_b2_ack;

    // #126/#127: match the real top -- WRAM cache ON, line count from
    // WRAM_CACHE_LINES (default 1 = #126's original single line).
    pce_sdram_bank2_client #(.ENABLE_CACHE(1), .CACHE_LINES(WRAM_CACHE_LINES)) wram_adapter (
        .clk(clk_sys), .rstn(rstn),
        .ram_din16(16'd0), .ram_wword(1'b0),   // wram never word-writes
        .ram_din(wc_din), .ram_req(wc_req), .ram_write(wc_write),
        .ram_addr(wc_addr), .ram_dout(wc_ram_dout), .ram_dout_w(),
        .ram_busy(wc_ram_busy),
        .b2_addr(wram_b2_addr), .b2_din(wram_b2_din), .b2_dout(wram_b2_dout),
        .b2_dqm(wram_b2_dqm), .b2_req(wram_b2_req), .b2_we(wram_b2_we), .b2_ack(wram_b2_ack)
    );

    // ---- the engine + SDRAM ---------------------------------------------
    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr;  wire [1:0] sdram_ba;  wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    pce_sdram_bank2 #(.RAM_CLOCK_SPEED(`B2_HZ), .CAS_LAT(`B2_CL)) engine (
        .clk(clk_ram), .reset_n(rstn), .ready(mem_ready),
        .rom_addr(rom_b2_addr), .rom_din(rom_b2_din), .rom_dout(rom_b2_dout),
        .rom_dout2(rom_b2_dout2),
        .rom_dqm(rom_b2_dqm), .rom_req(rom_b2_req), .rom_we(rom_b2_we), .rom_ack(rom_b2_ack),
        .wram_addr(wram_b2_addr), .wram_din(wram_b2_din), .wram_dout(wram_b2_dout),
        .wram_dqm(wram_b2_dqm), .wram_req(wram_b2_req), .wram_we(wram_b2_we), .wram_ack(wram_b2_ack),
        .sd_data(sdram_dq), .sd_addr(sdram_addr), .sd_dqm(sdram_dqm),
        .sd_ba(sdram_ba), .sd_cke(sdram_cke), .sd_cs(sdram_cs_n),
        .sd_we(sdram_wen_n), .sd_ras(sdram_ras_n), .sd_cas(sdram_cas_n)
    );

    sdram_model #(.BURST_LEN(2), .CAS_LAT(`B2_CL)) mem (
        .clk(clk_ram), .dq(sdram_dq), .addr(sdram_addr), .dqm(sdram_dqm),
        .ba(sdram_ba), .cs_n(sdram_cs_n), .ras_n(sdram_ras_n),
        .cas_n(sdram_cas_n), .we_n(sdram_wen_n)
    );

    // ---- scoreboard ---------------------------------------------------
    reg [7:0] wram_exp [0:8191];
    reg       valid    [0:8191];
    integer   i;
    initial for (i = 0; i < 8192; i = i + 1) valid[i] = 1'b0;

    integer rd_checked = 0, rd_bad = 0;
    integer rom_checked = 0, rom_bad = 0;
    integer rdy_bad = 0;
    integer wr_done  = 0;
    integer wd = 0;

    integer op_clks   = 0;
    integer wr_sum = 0, wr_n = 0, wr_max = 0;
    integer rd_sum = 0, rd_n = 0, rd_max = 0;
    integer rm_sum = 0, rm_n = 0, rm_max = 0;   // ROM-fetch control
    // #126: sequential-access accumulators -- see build_stream's own comment.
    integer rmseq_sum = 0, rmseq_n = 0, rmseq_max = 0;
    integer rdseq_sum = 0, rdseq_n = 0, rdseq_max = 0;
    // #127: bouncing-access accumulator -- round-robins reads across
    // BOUNCE_N distinct WRAM words. A 1-line cache misses on every one of
    // these (each read evicts the line the previous read just filled); an
    // N-line cache with N >= BOUNCE_N and no line aliasing hits on every one
    // after the first round. See build_stream.
    integer rbnc_sum = 0, rbnc_n = 0, rbnc_max = 0;

    task dump111;
        begin
            $display("#111  cycle clk_sys by kind (ideal on-chip = 6):");
            if (wr_n) $display("#111    work-RAM WRITE : n=%0d  avg=%0d.%02d  max=%0d  penalty avg=%0d.%02d clk_sys/access",
                               wr_n, wr_sum/wr_n, (wr_sum*100/wr_n)%100, wr_max,
                               (wr_sum-6*wr_n)/wr_n, ((wr_sum-6*wr_n)*100/wr_n)%100);
            if (rd_n) $display("#111    work-RAM READ  : n=%0d  avg=%0d.%02d  max=%0d  penalty avg=%0d.%02d clk_sys/access",
                               rd_n, rd_sum/rd_n, (rd_sum*100/rd_n)%100, rd_max,
                               (rd_sum-6*rd_n)/rd_n, ((rd_sum-6*rd_n)*100/rd_n)%100);
            if (rm_n) $display("#111    ROM fetch (hit): n=%0d  avg=%0d.%02d  max=%0d  (control -- 0 penalty expected)",
                               rm_n, rm_sum/rm_n, (rm_sum*100/rm_n)%100, rm_max);
            // #126: the ROM line is NOT an adapter-cache benefit -- measured
            // identical (8.00) with the adapter cache on and off. It is
            // rom_loader.v's OWN line cache, which predates #126. The ROM
            // adapter ships ENABLE_CACHE(0) for exactly that reason.
            if (rmseq_n) $display("#126    ROM fetch SEQUENTIAL : n=%0d  avg=%0d.%02d  max=%0d  (rom_loader's OWN line cache, NOT the adapter cache -- same 8.00 either way)",
                               rmseq_n, rmseq_sum/rmseq_n, (rmseq_sum*100/rmseq_n)%100, rmseq_max);
            if (rdseq_n) $display("#126    work-RAM READ SEQUENTIAL (after sequential write) : n=%0d  avg=%0d.%02d  max=%0d  (the REAL adapter-cache benefit: 15.00 with ENABLE_CACHE(0), 8.25 with (1))",
                               rdseq_n, rdseq_sum/rdseq_n, (rdseq_sum*100/rdseq_n)%100, rdseq_max);
            if (rbnc_n) $display("#127    work-RAM READ BOUNCING across %0d words : n=%0d  avg=%0d.%02d  max=%0d  (CACHE_LINES=%0d -- 1-line cache should show ~all-miss avg near 15, N-line no-alias should show near-all-hit avg near 8.25 after the first round)",
                               BOUNCE_N, rbnc_n, rbnc_sum/rbnc_n, (rbnc_sum*100/rbnc_n)%100, rbnc_max, WRAM_CACHE_LINES);
        end
    endtask

    // ---- W_REL / jam watchdogs (the #103 mechanism, named) -----------
    localparam [2:0] W_IDLE = 3'd0, W_REL = 3'd3;
    integer wrel_stuck = 0;      // consecutive clk_sys with DUT st == W_REL
    integer stall_len  = 0;      // consecutive clk_sys the CPU engine is frozen
    reg     failed = 0;

    always @(posedge clk_sys) begin
        if (wdut.st == W_REL) wrel_stuck <= wrel_stuck + 1; else wrel_stuck <= 0;
        if (wrel_stuck > 40 && !failed) begin
            failed <= 1;
            $display("FAIL  #103 JAM: wram_sdram stuck in W_REL for >40 clk_sys -- W_REL never saw the CPU advance. This is the #104 non-boot.");
            $display("DEBUG op_ptr=%0d cur_kind=%0d cur_off=%0h wram_rdy=%b cpu_ce=%b mc_cnt=%0d wait_n=%b t=%0t",
                      op_ptr, cur_kind, cur_off, wram_rdy, cpu_ce, mc_cnt, wait_n, $time);
        end
        if (stall_len > 20000 && !failed) begin
            failed <= 1;
            $display("FAIL  #103 JAM: CPU engine frozen >20000 clk_sys (WAIT_N low forever) -- adapter/engine locked.");
            $display("DEBUG op_ptr=%0d cur_kind=%0d cur_off=%0h wram_rdy=%b rom_rdy_ldr=%b wdut.st=%0d ram_busy=%b ram_req=%b adapter.state=%0d fill_idx=%0d",
                      op_ptr, cur_kind, cur_off, wram_rdy, rom_rdy_ldr, wdut.st, wc_ram_busy, wc_req,
                      wram_adapter.state, wram_adapter.fill_idx);
        end
    end

    // ---- global watchdog -------------------------------------------
    always @(posedge clk_sys) begin
        wd <= wd + 1;
        if (wd > 12_000_000 || failed) begin
            $display("============================================================");
            $display("RESULT WREL_LEGACY=%0d rd_checked=%0d rd_bad=%0d rom_checked=%0d rom_bad=%0d rdy_bad=%0d wr_done=%0d",
                     WREL_LEGACY, rd_checked, rd_bad, rom_checked, rom_bad, rdy_bad, wr_done);
            // #112 (2026-09-16 follow-up): gate on sdram_model.v's own
            // ACTIVATE-while-open protocol checker, same as sim/tb_bank2.v /
            // sim/tb_bank2_stream.v already do -- this bench (the real
            // wram_sdram.v/rom_loader.v adapters, not a synthetic driver)
            // never read it before.
            $display("RESULT activate_while_open_violations=%0d (sdram_model.v protocol check)",
                      mem.activate_while_open_violations);
            if (!failed && rd_bad == 0 && rom_bad == 0 && rdy_bad == 0
                && rd_checked > 0 && rom_checked > 0
                && mem.activate_while_open_violations == 0)
                $display("PASS  work-RAM read-after-write coherent at real CPU cadence; ROM fetch unaffected; no W_REL jam; no protocol violations");
            else if (mem.activate_while_open_violations > 0)
                $display("FAIL  ACTIVATE-while-open protocol violation(s) -- see PROTOCOL VIOLATION lines above");
            else
                $display("FAIL  see lines above%s", failed ? " (jam watchdog)" : "");
            dump111;
            $finish;
        end
    end

    // ================================================================
    //  Scripted CPU cycle stream (unchanged from sim/tb_wram.v)
    // ================================================================
    localparam K_WWR = 0, K_WRD = 1, K_ROM = 2, K_GAP = 3,
               // #126: sequential variants -- same verification as K_ROM/K_WRD,
               // tracked with their OWN cycle-count accumulators so a cache
               // benefit shows up cleanly instead of being averaged away by
               // the rest of this stream's deliberately-scattered addresses
               // (broad correctness coverage, not a locality model).
               K_ROMSEQ = 4, K_WRDSEQ = 5,
               // #127: round-robin read across BOUNCE_N distinct words -- the
               // access pattern a wider cache is actually for (a lookup table
               // / work buffer bounce), tracked separately from K_WRD so the
               // effect isn't averaged away.
               K_RBOUNCE = 6;
    localparam integer BOUNCE_N    = 4;     // words bounced across
    localparam integer BOUNCE_ROUNDS = 200; // round-robin passes
    localparam integer MAXOP = 16384;   // #126: was 8192 -- the new sequential
                                        // segment (768 ops) pushed the original
                                        // 7664-op stream to 8432, overflowing it.
                                        // #127 adds BOUNCE_N + BOUNCE_N*BOUNCE_ROUNDS
                                        // more (804 at the defaults above) -- still
                                        // well inside 16384.
    reg [2:0]  op_kind [0:MAXOP-1];
    reg [12:0] op_off  [0:MAXOP-1];   // work-RAM offset (bytes)
    reg [21:0] op_rom  [0:MAXOP-1];   // ROM address
    reg [7:0]  op_dat  [0:MAXOP-1];
    integer    n_ops = 0;

    task push_wwr(input [12:0] off, input [7:0] d);
        begin op_kind[n_ops]=K_WWR; op_off[n_ops]=off; op_dat[n_ops]=d; n_ops=n_ops+1; end
    endtask
    task push_wrd(input [12:0] off);
        begin op_kind[n_ops]=K_WRD; op_off[n_ops]=off; n_ops=n_ops+1; end
    endtask
    task push_rom(input [21:0] a);
        begin op_kind[n_ops]=K_ROM; op_rom[n_ops]=a; n_ops=n_ops+1; end
    endtask
    task push_gap; begin op_kind[n_ops]=K_GAP; n_ops=n_ops+1; end endtask
    task push_romseq(input [21:0] a);
        begin op_kind[n_ops]=K_ROMSEQ; op_rom[n_ops]=a; n_ops=n_ops+1; end
    endtask
    task push_wrdseq(input [12:0] off);
        begin op_kind[n_ops]=K_WRDSEQ; op_off[n_ops]=off; n_ops=n_ops+1; end
    endtask
    task push_rbounce(input [12:0] off);
        begin op_kind[n_ops]=K_RBOUNCE; op_off[n_ops]=off; n_ops=n_ops+1; end
    endtask

    integer k, j;
    reg [12:0] off;
    task build_stream;
        begin
            n_ops = 0;

            push_rom(22'h000010); push_rom(22'h000044); push_rom(22'h0006c0);

            for (k = 0; k < 512; k = k + 1)
                push_wwr((k*16) & 13'h1FFF, ((k*16) & 8'hFF) ^ 8'hA5);
            for (k = 0; k < 512; k = k + 1)
                push_wrd((k*16) & 13'h1FFF);

            for (k = 0; k < 300; k = k + 1) begin
                off = (k*7) & 13'h1FFF;
                push_wwr(off, k[7:0] ^ 8'h3C);
                push_wrd(off);
            end

            for (k = 0; k < 120; k = k + 1) begin
                off = 13'h0000 + ((k*3) & 13'h01FF);
                push_wwr(off, 8'hFF);
                push_wwr(off, k[7:0] ^ 8'h5A);
                push_wrd(off);
            end

            for (k = 0; k < 900; k = k + 1) begin
                off = (($random) & 13'h01FF);
                push_wwr(off, $random);
                push_wrd(off);
                if (k % 4 == 0) push_rom($random & (ROM_BYTES-1));
                if (k % 9 == 0) push_gap;
            end

            for (k = 0; k < 1200; k = k + 1) begin
                off = (($random) & 13'h1FFF);
                push_wwr(off, $random);
                push_wrd(off);
                if (k % 3 == 0) push_rom($random & (ROM_BYTES-1));
                if (k % 5 == 0) push_wrd(($random) & 13'h1FFF);
            end

            for (k = 0; k < 512; k = k + 1)
                push_wrd((k*16) & 13'h1FFF);

            // #126: SEQUENTIAL segment -- everything above is deliberately
            // scattered (broad correctness coverage). This models the real
            // HuC6280 access pattern the cache is FOR: PC incrementing
            // through code (ROM), and a buffer written then read back in
            // order (WRAM). 256 consecutive ROM bytes = 64 words -> at most
            // 64 misses, up to 192 hits if the cache works. Same for a
            // 256-byte WRAM buffer: write it forward, then read it back
            // forward (write-invalidate-then-refill-then-hit, the realistic
            // write/read-back shape, not a synthetic same-address hammer).
            for (k = 0; k < 256; k = k + 1)
                push_romseq(22'h000100 + k);

            for (k = 0; k < 256; k = k + 1)
                push_wwr(13'h0400 + k[12:0], k[7:0] ^ 8'h5A);
            for (k = 0; k < 256; k = k + 1)
                push_wrdseq(13'h0400 + k[12:0]);

            // #127: BOUNCING segment -- BOUNCE_N distinct words, 4 bytes
            // (one word) apart, so their word-index low bits cycle
            // 0..BOUNCE_N-1 and land on BOUNCE_N distinct direct-mapped
            // lines when CACHE_LINES>=BOUNCE_N -- the access pattern a wider
            // cache is FOR (a lookup table / work buffer bounce), and the
            // best case this ticket's own bar asks whether it actually
            // helps. Write each once, then round-robin read them
            // BOUNCE_ROUNDS times.
            for (k = 0; k < BOUNCE_N; k = k + 1)
                push_wwr(13'h0500 + k[12:0]*4, k[7:0] ^ 8'hC3);
            for (k = 0; k < BOUNCE_N*BOUNCE_ROUNDS; k = k + 1)
                push_rbounce(13'h0500 + (k % BOUNCE_N)*4);
        end
    endtask

    // ================================================================
    //  Modelled HuC6280 memory-cycle engine (unchanged from sim/tb_wram.v)
    // ================================================================
    localparam integer CYC = 5;
    wire wait_n = wram_rdy & rom_rdy_ldr;

    integer  op_ptr   = 0;
    reg [2:0] cur_kind = K_GAP;
    reg [12:0] cur_off = 0;
    reg [21:0] cur_rom = 0;
    reg [7:0]  cur_dat = 0;
    reg        cur_saw_rdy_low = 0;
    reg [4:0]  mc_cnt = 0;
    reg        run = 0;
    reg        done = 0;

    // #126: gate on !done too. Without it, cur_kind/cur_off hold their LAST
    // value forever once the scripted stream ends -- ext_ce/ext_rd stay
    // stuck asserted on a stale, unchanging strobe. wram_sdram.v correctly
    // (per real hardware semantics: a strobe seen again in W_IDLE after
    // cpu_ce IS a new access, #103's own contract) launches a spurious
    // extra access off that stale strobe once it returns to W_IDLE -- which
    // then waits forever for a cpu_ce this driver will never generate again
    // (`done` already stopped it). Before #126's cache, the real round trip
    // was slow enough that $finish always fired first; the cache is fast
    // enough to expose the race. Real hardware has no "test ends" moment,
    // so this was always a harness gap, never reachable there.
    always @(*) begin
        ext_ce = run & !done & ((cur_kind == K_WWR) | (cur_kind == K_WRD) | (cur_kind == K_WRDSEQ) | (cur_kind == K_RBOUNCE));
        ext_wr = run & !done & (cur_kind == K_WWR);
        ext_rd = run & !done & ((cur_kind == K_WRD) | (cur_kind == K_WRDSEQ) | (cur_kind == K_RBOUNCE));
        ext_a  = EXT_BASE | {9'b0, cur_off};
        ext_do = cur_dat;
        rom_rd = run & !done & ((cur_kind == K_ROM) | (cur_kind == K_ROMSEQ));
        rom_a  = cur_rom;
    end

    task load_op(input integer p);
        begin
            cur_kind = op_kind[p];
            cur_off  = op_off[p];
            cur_rom  = op_rom[p];
            cur_dat  = op_dat[p];
            cur_saw_rdy_low = 0;
        end
    endtask

    task check_completed;
        begin
            case (cur_kind)
            K_WWR: begin
                wram_exp[cur_off] <= cur_dat;
                valid[cur_off]    <= 1'b1;
                wr_done = wr_done + 1;
                if (!cur_saw_rdy_low) begin
                    rdy_bad = rdy_bad + 1;
                    $display("FAIL  WR off=%0h completed with no wram_rdy stall (t=%0t)", cur_off, $time);
                end
            end
            K_WRD: begin
                if (valid[cur_off]) begin
                    rd_checked = rd_checked + 1;
                    if (ext_di !== wram_exp[cur_off]) begin
                        rd_bad = rd_bad + 1;
                        $display("FAIL  RD off=%0h got=%02h exp=%02h (t=%0t)",
                                 cur_off, ext_di, wram_exp[cur_off], $time);
                    end
                end
                if (!cur_saw_rdy_low) begin
                    rdy_bad = rdy_bad + 1;
                    $display("FAIL  RD off=%0h completed with no wram_rdy stall (t=%0t)", cur_off, $time);
                end
            end
            K_ROM, K_ROMSEQ: begin
                if (rom_hit) begin
                    rom_checked = rom_checked + 1;
                    if (rom_do !== img_ref[cur_rom]) begin
                        rom_bad = rom_bad + 1;
                        $display("FAIL  ROM a=%05h got=%02h exp=%02h (t=%0t)",
                                 cur_rom, rom_do, img_ref[cur_rom], $time);
                    end
                end else begin
                    rom_bad = rom_bad + 1;
                    $display("FAIL  ROM a=%05h never hit (t=%0t)", cur_rom, $time);
                end
            end
            K_WRDSEQ: begin
                if (valid[cur_off]) begin
                    rd_checked = rd_checked + 1;
                    if (ext_di !== wram_exp[cur_off]) begin
                        rd_bad = rd_bad + 1;
                        $display("FAIL  RDSEQ off=%0h got=%02h exp=%02h (t=%0t)",
                                 cur_off, ext_di, wram_exp[cur_off], $time);
                    end
                end
                if (!cur_saw_rdy_low) begin
                    rdy_bad = rdy_bad + 1;
                    $display("FAIL  RDSEQ off=%0h completed with no wram_rdy stall (t=%0t)", cur_off, $time);
                end
            end
            K_RBOUNCE: begin
                if (valid[cur_off]) begin
                    rd_checked = rd_checked + 1;
                    if (ext_di !== wram_exp[cur_off]) begin
                        rd_bad = rd_bad + 1;
                        $display("FAIL  RBOUNCE off=%0h got=%02h exp=%02h (t=%0t)",
                                 cur_off, ext_di, wram_exp[cur_off], $time);
                    end
                end
                if (!cur_saw_rdy_low) begin
                    rdy_bad = rdy_bad + 1;
                    $display("FAIL  RBOUNCE off=%0h completed with no wram_rdy stall (t=%0t)", cur_off, $time);
                end
            end
            default: ; // K_GAP: nothing
            endcase
        end
    endtask

    always @(posedge clk_sys) begin
        cpu_ce <= 1'b0;
        if (!run) begin
            mc_cnt <= 0;
        end else if (!done) begin
            if (wram_rdy == 1'b0) cur_saw_rdy_low <= 1'b1;
            op_clks = op_clks + 1;
            if (mc_cnt == CYC) begin
                if (wait_n) begin
                    cpu_ce <= 1'b1;
                    mc_cnt <= 0;
                    stall_len <= 0;
                    case (cur_kind)
                    K_WWR: begin wr_sum = wr_sum + op_clks; wr_n = wr_n + 1;
                                 if (op_clks > wr_max) wr_max = op_clks; end
                    K_WRD: begin rd_sum = rd_sum + op_clks; rd_n = rd_n + 1;
                                 if (op_clks > rd_max) rd_max = op_clks; end
                    K_ROM: begin rm_sum = rm_sum + op_clks; rm_n = rm_n + 1;
                                 if (op_clks > rm_max) rm_max = op_clks; end
                    K_ROMSEQ: begin rmseq_sum = rmseq_sum + op_clks; rmseq_n = rmseq_n + 1;
                                 if (op_clks > rmseq_max) rmseq_max = op_clks; end
                    K_WRDSEQ: begin rdseq_sum = rdseq_sum + op_clks; rdseq_n = rdseq_n + 1;
                                 if (op_clks > rdseq_max) rdseq_max = op_clks; end
                    K_RBOUNCE: begin rbnc_sum = rbnc_sum + op_clks; rbnc_n = rbnc_n + 1;
                                 if (op_clks > rbnc_max) rbnc_max = op_clks; end
                    default: ;
                    endcase
                    op_clks = 0;
                    check_completed;
                    if (op_ptr + 1 >= n_ops) begin
                        done <= 1'b1;
                    end else begin
                        op_ptr <= op_ptr + 1;
                        load_op(op_ptr + 1);
                    end
                end else begin
                    stall_len <= stall_len + 1;
                end
            end else begin
                mc_cnt <= mc_cnt + 1'b1;
            end
        end
    end

    // ---- run control --------------------------------------------------
    integer t;
    initial begin
        rstn = 0;
        build_stream;
        repeat (40) @(posedge clk_ram);
        rstn = 1;

        t = 0;
        while (!mem_ready && t < 400000) begin @(posedge clk_ram); t = t + 1; end
        if (!mem_ready) begin $display("FAIL  sdram never became ready"); $finish; end

        @(negedge clk_sys);
        if (!wram_rdy) begin
            $display("FAIL  wram_rdy low at idle after reset");
            rdy_bad = rdy_bad + 1;
        end

        t = 0;
        while (loading && t < 2000000) begin @(posedge clk_sys); t = t + 1; end
        if (loading) begin $display("FAIL  loader never left `loading`"); $finish; end
        $display("INFO  copy done: rom_ok=%b sdram_ok=%b  n_ops=%0d", rom_ok, sdram_ok, n_ops);

        repeat (20) @(posedge clk_sys);
        @(negedge clk_sys);
        load_op(0);
        op_ptr = 0;
        run = 1;

        t = 0;
        while (!done && t < 11_000_000) begin @(posedge clk_sys); t = t + 1; end

        repeat (50) @(posedge clk_sys);
        $display("============================================================");
        $display("RESULT WREL_LEGACY=%0d rd_checked=%0d rd_bad=%0d rom_checked=%0d rom_bad=%0d rdy_bad=%0d wr_done=%0d",
                 WREL_LEGACY, rd_checked, rd_bad, rom_checked, rom_bad, rdy_bad, wr_done);
        $display("RESULT activate_while_open_violations=%0d (sdram_model.v protocol check)",
                  mem.activate_while_open_violations);
        if (!failed && rd_bad == 0 && rom_bad == 0 && rdy_bad == 0
            && rd_checked > 0 && rom_checked > 0 && done
            && mem.activate_while_open_violations == 0)
            $display("PASS  work-RAM read-after-write coherent at real CPU cadence; ROM fetch unaffected; no W_REL jam; no protocol violations");
        else if (mem.activate_while_open_violations > 0)
            $display("FAIL  ACTIVATE-while-open protocol violation(s) -- see PROTOCOL VIOLATION lines above");
        else
            $display("FAIL  see lines above%s", (!done) ? " (stream did not finish)" : "");
        dump111;
        $finish;
    end
endmodule
