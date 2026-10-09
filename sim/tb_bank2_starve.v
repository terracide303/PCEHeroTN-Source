//
// tb_bank2_starve.v -- #112 hardware-hang investigation, 2026-09-16.
//
// Dennis's own trial (docs/SDRAM_PORT.md #112, 0x5AAA) froze the real game
// shortly after boot: a rendered fragment, then nothing -- consistent with the
// CPU stuck forever on a memory access that never completes.
//
// sim/tb_bank2.v's own Phase C (ROM+WRAM concurrent, PSEUDO-RANDOM traffic)
// already passed clean, including a "concurrent latency < 1.3x isolated"
// AVERAGE check -- but that is an average over ~4000 ops of traffic that
// naturally de-correlates. It cannot see a worst-case, hand-picked ADVERSARIAL
// phase alignment, and a real CPU's ROM-fetch cadence is anything but random
// -- it is periodic, and periodic signals are exactly what can stay
// perfectly phase-locked against another periodic signal indefinitely.
//
// rtl/pce_sdram_bank2.v's own RAS-pick arbitration (the `if (bank_req0...)
// ... else if (bank_req1...)` chain) gives ROM (bank 0) FIXED, unconditional
// priority over WRAM (bank 1) with NO fairness/rotation mechanism -- confirmed
// by reading the RTL, not assumed. (The reference sdram_amr.sv's own
// `reservewrite`/`writepending` mechanism looked like it might be the missing
// piece, but on reading ITS context it turned out to be VRAM-specific bus
// reservation -- we have no VRAM client on this engine, so nothing to port.)
//
// THIS bench asks the question tb_bank2.v's random traffic could not: if ROM
// requests are saturated -- back-to-back, zero gap, forever, worst case for
// any client sharing the RAS-pick stage with it -- does a SINGLE pending WRAM
// write ever get serviced, and how long does it actually take?
//
// Build / run: sh sim/run_bank2_starve.sh
`timescale 1ns/1ps
// #227: `define CL3 runs the engine + model at CAS latency 3 (and, in the
// clk_sys benches, clk_ram at 129.6 MHz / 3:1). Default = CL2, as shipped.
`ifdef CL3
  `define B2_CL 3
`else
  `define B2_CL 2
`endif

module tb_bank2_starve;

    reg clk = 0, rstn = 0;
    always #6.41026 clk = ~clk;   // 78.0 MHz, same as tb_bank2.v

    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    reg  [18:0] rom_addr_r,  wram_addr_r;
    reg  [31:0] rom_din_r,   wram_din_r;
    wire [31:0] rom_dout,    wram_dout;
    reg  [3:0]  rom_dqm_r,   wram_dqm_r;
    reg         rom_req_r = 0,  wram_req_r = 0;
    reg         rom_we_r,   wram_we_r;
    wire        rom_ack,    wram_ack;
    wire        ready;

    wire [31:0] sd_data;
    wire [10:0] sd_addr;
    wire [3:0]  sd_dqm;
    wire [1:0]  sd_ba;
    wire        sd_cke, sd_cs, sd_we, sd_ras, sd_cas;

    pce_sdram_bank2 #(.CAS_LAT(`B2_CL)) dut (
        .clk(clk), .reset_n(rstn), .ready(ready),
        .rom_addr(rom_addr_r), .rom_din(rom_din_r), .rom_dout(rom_dout),
        .rom_dqm(rom_dqm_r), .rom_req(rom_req_r), .rom_we(rom_we_r), .rom_ack(rom_ack),
        .wram_addr(wram_addr_r), .wram_din(wram_din_r), .wram_dout(wram_dout),
        .wram_dqm(wram_dqm_r), .wram_req(wram_req_r), .wram_we(wram_we_r), .wram_ack(wram_ack),
        .sd_data(sd_data), .sd_addr(sd_addr), .sd_dqm(sd_dqm), .sd_ba(sd_ba),
        .sd_cke(sd_cke), .sd_cs(sd_cs), .sd_we(sd_we), .sd_ras(sd_ras), .sd_cas(sd_cas)
    );

    sdram_model #(.BURST_LEN(2), .CAS_LAT(`B2_CL)) mem (
        .clk(clk), .dq(sd_data), .addr(sd_addr), .dqm(sd_dqm), .ba(sd_ba),
        .cs_n(sd_cs), .ras_n(sd_ras), .cas_n(sd_cas), .we_n(sd_we)
    );

    // ---- ROM: saturated back-to-back reads, zero gap, forever ------------
    // Real CPU fetches can't literally issue a new one the instant the last
    // ack lands (there's decode time), but zero-gap is the WORST case for
    // anything sharing the RAS-pick stage with ROM, and worst case is exactly
    // what a hand-picked adversarial test should try.
    reg rom_running = 0;
    integer rom_ops = 0;
    reg [18:0] rseed_rom = 19'h4A11;

    task rom_op;
        begin
            rom_addr_r = rseed_rom;
            rseed_rom  = rseed_rom * 19'h4D + 19'h39;
            rom_din_r  = 32'hDEADBEEF;
            rom_dqm_r  = 4'h0;
            rom_we_r   = 1'b0;             // pure reads -- CPU instruction fetch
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

    // ---- WRAM: ONE pending write, fired once, timed -----------------------
    integer wram_t0, wram_latency = -1;
    reg     wram_done = 0;

    task wram_write_once;
        begin
            wram_addr_r = 19'h100;
            wram_din_r  = 32'h12345678;
            wram_dqm_r  = 4'h0;
            wram_we_r   = 1'b1;
            wram_t0     = cyc;
            wram_req_r  = ~wram_req_r;
            @(posedge clk);
            while (wram_ack !== wram_req_r) @(posedge clk);
            wram_latency = cyc - wram_t0;
            wram_done = 1;
        end
    endtask

    // ---- watchdog: if this fires, the write really did starve forever -----
    // Generous bound: normal serviced latency is ~10-20 clk_ram per the
    // BANK_DELAY=10 pipeline. 5000 cycles is >100x that -- nothing this slow
    // is "eventually fine," it is starved.
    integer wd = 0;
    reg watchdog_fired = 0;
    always @(posedge clk) begin
        wd = wd + 1;
        if (!wram_done && wd > 5000) begin
            watchdog_fired = 1;
            $display("RESULT wram_write starved past 5000 clk_ram under saturated ROM reads");
            $display("FAIL  WRAM write never completed -- this IS the hang theory, confirmed in sim");
            $finish;
        end
    end

    initial begin
        rstn = 0;
        repeat (10) @(posedge clk);
        rstn = 1;

        wd = 0;
        while (!ready && wd < 100000) @(posedge clk);
        if (!ready) begin $display("FAIL  ready never asserted"); $finish; end
        $display("INFO  init done at cyc=%0d", cyc);

        // Start ROM saturating the bus FIRST, let it settle into steady state.
        rom_running = 1;
        repeat (200) @(posedge clk);
        $display("INFO  ROM saturated: %0d ops completed in 200+10 cycles of warmup", rom_ops);

        // Now fire the one WRAM write while ROM keeps hammering, unabated.
        wd = 0;
        wram_write_once;

        if (!watchdog_fired) begin
            $display("RESULT wram_write_latency=%0d clk_ram (ROM stayed saturated throughout)", wram_latency);
            if (wram_latency < 200)
                $display("PASS  WRAM write serviced promptly (%0d clk_ram) even under saturated ROM reads -- no starvation", wram_latency);
            else
                $display("MARGINAL  WRAM write eventually serviced but took %0d clk_ram -- slow, not starved; worth a second look if this grows with run length", wram_latency);
        end
        $finish;
    end

endmodule
