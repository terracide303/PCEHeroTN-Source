//
// tb_bank2_wram_idle_refresh.v -- #112, 2026-09-16.
//
// tb_bank2_starve.v already asked "does a WRAM CLIENT write get serviced under
// saturated ROM" and found yes, promptly (~4 clk_ram). This bench asks the
// question that one does NOT cover: does WRAM's own REFRESH get serviced when
// WRAM issues ZERO client requests at all -- fully idle, never even toggling
// wram_req -- for a sustained run spanning many refresh periods, while ROM
// stays saturated throughout.
//
// Why this is a different case: refresh_schedule's `allow` gate (the
// romsync_ctr/wramsync_ctr window in pce_sdram_bank2.v) only opens on a CLIENT
// req edge. If WRAM never toggles, `allow` never reopens after the initial
// reset window -- need_refresh_wram then depends ENTIRELY on force_refresh_wram
// (the free-running, allow-independent timeout path) to ever assert. And once
// bank_req1 is asserted (refresh or otherwise), it still has to win the fixed
// RAS-stage priority against bank 0 (ROM), which is checked FIRST every cycle
// (rtl/pce_sdram_bank2.v ~455-481, `if (bank_req0...) ... else if
// (bank_req1...)`, no rotation). tb_bank2_starve.v's header already reads this
// out and confirms it, but only measured a WRAM WRITE slipping into ROM's
// natural per-op gaps -- a refresh, gated differently (force-driven, not
// req-toggle-driven), was never separately measured.
//
// Build / run: sh sim/run_bank2_wram_idle_refresh.sh
`timescale 1ns/1ps
// #227: `define CL3 runs the engine + model at CAS latency 3 (and, in the
// clk_sys benches, clk_ram at 129.6 MHz / 3:1). Default = CL2, as shipped.
`ifdef CL3
  `define B2_CL 3
`else
  `define B2_CL 2
`endif

module tb_bank2_wram_idle_refresh;

    reg clk = 0, rstn = 0;
    always #6.41026 clk = ~clk;   // 78.0 MHz, matches the #112 diagnostic build's clk_ram

    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    reg  [18:0] rom_addr_r,  wram_addr_r;
    reg  [31:0] rom_din_r,   wram_din_r;
    wire [31:0] rom_dout,    wram_dout;
    reg  [3:0]  rom_dqm_r,   wram_dqm_r;
    reg         rom_req_r = 0,  wram_req_r = 0;   // wram_req_r NEVER toggles -- the point
    reg         rom_we_r,   wram_we_r;
    wire        rom_ack,    wram_ack;
    wire        ready;

    wire [31:0] sd_data;
    wire [10:0] sd_addr;
    wire [3:0]  sd_dqm;
    wire [1:0]  sd_ba;
    wire        sd_cke, sd_cs, sd_we, sd_ras, sd_cas;

    wire        dbg_need_refresh_wram, dbg_force_refresh_wram;
    wire        dbg_bank_rfsh1;

    pce_sdram_bank2 #(.CAS_LAT(`B2_CL)) dut (
        .clk(clk), .reset_n(rstn), .ready(ready),
        .rom_addr(rom_addr_r), .rom_din(rom_din_r), .rom_dout(rom_dout),
        .rom_dqm(rom_dqm_r), .rom_req(rom_req_r), .rom_we(rom_we_r), .rom_ack(rom_ack),
        .wram_addr(wram_addr_r), .wram_din(wram_din_r), .wram_dout(wram_dout),
        .wram_dqm(wram_dqm_r), .wram_req(wram_req_r), .wram_we(wram_we_r), .wram_ack(wram_ack),
        .sd_data(sd_data), .sd_addr(sd_addr), .sd_dqm(sd_dqm), .sd_ba(sd_ba),
        .sd_cke(sd_cke), .sd_cs(sd_cs), .sd_we(sd_we), .sd_ras(sd_ras), .sd_cas(sd_cas),
        .dbg_need_refresh_wram(dbg_need_refresh_wram),
        .dbg_force_refresh_wram(dbg_force_refresh_wram),
        .dbg_bank_rfsh1(dbg_bank_rfsh1)
    );

    sdram_model #(.BURST_LEN(2), .CAS_LAT(`B2_CL)) mem (
        .clk(clk), .dq(sd_data), .addr(sd_addr), .dqm(sd_dqm), .ba(sd_ba),
        .cs_n(sd_cs), .ras_n(sd_ras), .cas_n(sd_cas), .we_n(sd_we)
    );

    // ---- ROM: saturated back-to-back reads, zero gap, forever -------------
    // Identical driver to tb_bank2_starve.v.
    reg rom_running = 0;
    integer rom_ops = 0;
    reg [18:0] rseed_rom = 19'h4A11;

    task rom_op;
        begin
            rom_addr_r = rseed_rom;
            rseed_rom  = rseed_rom * 19'h4D + 19'h39;
            rom_din_r  = 32'hDEADBEEF;
            rom_dqm_r  = 4'h0;
            rom_we_r   = 1'b0;
            rom_req_r  = ~rom_req_r;
            @(posedge clk);
            while (rom_ack !== rom_req_r) @(posedge clk);
            rom_ops = rom_ops + 1;
        end
    endtask

    initial begin
        while (1) begin
            while (!rom_running) @(posedge clk);
            rom_op;
        end
    end

    // ---- WRAM: held idle. wram_req_r never changes from its initial 0. ----
    initial begin
        wram_addr_r = 19'h0;
        wram_din_r  = 32'h0;
        wram_dqm_r  = 4'hF;
        wram_we_r   = 1'b0;
        // wram_req_r stays 0 forever -- no task ever drives it.
    end

    // ---- refresh completion tracking on bank 1 (WRAM) ----------------------
    // need_refresh_wram falling edge = a refresh actually completed
    // (refresh_schedule clears need_refresh_r/force_refresh_r on its own
    // `refreshing` pulse -- see the module body). Rising edge = one became due.
    reg need_prev = 0;
    integer due_cyc = -1;
    integer completions = 0;
    integer last_complete_cyc = 0;
    integer max_gap = 0;
    integer max_pending = 0;
    reg     ever_force_stuck = 0;

    // Generous bound: force_refresh should never sit asserted longer than a
    // handful of TICKS_PER_REFRESH periods before completing. TICKS_PER_REFRESH
    // at 78 MHz / 64ms / 2048 rows works out to ~2435 clk_ram (see the module's
    // own localparam derivation) -- 5x that is ~12175, round to 15000 for margin.
    localparam PENDING_FAIL_BOUND = 15000;

    always @(posedge clk) begin
        if (rstn) begin
            if (dbg_need_refresh_wram && !need_prev) due_cyc = cyc;
            if (!dbg_need_refresh_wram && need_prev) begin
                completions = completions + 1;
                if (due_cyc >= 0) begin
                    if ((cyc - due_cyc) > max_pending) max_pending = cyc - due_cyc;
                end
                if (last_complete_cyc > 0) begin
                    if ((cyc - last_complete_cyc) > max_gap) max_gap = cyc - last_complete_cyc;
                end
                last_complete_cyc = cyc;
            end
            if (dbg_need_refresh_wram && due_cyc >= 0 && (cyc - due_cyc) > PENDING_FAIL_BOUND)
                ever_force_stuck = 1;
            need_prev = dbg_need_refresh_wram;
        end
    end

    localparam RUN_CYCLES = 300000;   // ~120+ nominal TICKS_PER_REFRESH periods

    initial begin
        rstn = 0;
        repeat (10) @(posedge clk);
        rstn = 1;

        while (!ready) @(posedge clk);
        $display("INFO  init done at cyc=%0d", cyc);

        rom_running = 1;
        repeat (RUN_CYCLES) @(posedge clk);

        $display("RESULT rom_ops=%0d completions=%0d max_pending_before_complete=%0d max_gap_between_completions=%0d",
                  rom_ops, completions, max_pending, max_gap);

        if (ever_force_stuck) begin
            $display("FAIL  WRAM refresh sat pending past %0d clk_ram at least once -- starvation under saturated ROM + idle WRAM, confirmed in sim", PENDING_FAIL_BOUND);
        end else if (completions == 0) begin
            $display("FAIL  WRAM refresh never completed once in %0d clk_ram of saturated ROM + idle WRAM", RUN_CYCLES);
        end else begin
            $display("PASS  WRAM refresh completed %0d times, worst pending-before-complete=%0d clk_ram, worst gap=%0d clk_ram -- no starvation seen", completions, max_pending, max_gap);
        end
        $finish;
    end

endmodule
