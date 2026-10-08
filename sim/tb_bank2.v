// #112 -- standalone bench for rtl/pce_sdram_bank2.v, the new bank-interleaved
// SDRAM engine (docs/captures/bank_interleave_spec.md implementation order,
// step 1). Modelled on sim/tb_wram.v's shape: the real DUT against the real
// sim/sdram_model.v, no VDC/CPU/loader in the way (those come at step 3).
//
// Drives synthetic ROM + WRAM traffic and checks the two things the spec's
// step 1 asks for, with numbers:
//
//   (a) CORRECTNESS -- neither client ever sees stale/corrupted data under
//       randomised read/write/RMW traffic on BOTH clients at once, including
//       through several refresh cycles on each bank.
//
//   (b) THE INTERLEAVING CLAIM, MEASURED -- three phases: ROM hammered alone,
//       WRAM hammered alone, then BOTH hammered at once. If the two clients
//       are truly interleaved (separate banks, overlapping pipeline stages),
//       each client's average cycles-per-access in the CONCURRENT phase
//       should stay close to its OWN isolated-phase number. Under the OLD
//       serial engine (source/nanomig/sdram.sv, one FSM for both ports) the
//       same experiment would show concurrent latency roughly DOUBLE the
//       isolated number, because a second client can only ever get the
//       other's leftover slots on that engine. This bench measures the new
//       engine's number; it does not re-run the old engine here (that would
//       need pce_sdram_ctrl.v's sync/video_ce machinery as a second,
//       independent variable) -- the old engine's ~9-11 clk_ram-per-access,
//       purely-serial figure is already measured and documented (#111,
//       docs/SIM_NOTES.md 2026-09-08; bank_interleave_spec.md S1b).
//
// Build / run: sh sim/run_bank2.sh
`timescale 1ns/1ps
// #227: `define CL3 runs the engine + model at CAS latency 3 (and, in the
// clk_sys benches, clk_ram at 129.6 MHz / 3:1). Default = CL2, as shipped.
`ifdef CL3
  `define B2_CL 3
`else
  `define B2_CL 2
`endif

module tb_bank2;

    // clk_ram at today's golden-sample rate (bank_interleave_spec.md S3,
    // 78.0 MHz) -- matches refresh_schedule's default RAM_CLOCK_SPEED so the
    // refresh cadence measured here is the real one, not a placeholder.
    reg clk = 0, rstn = 0;
    always #6.41026 clk = ~clk;   // 78.0 MHz

    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    // ---- DUT ports ------------------------------------------------------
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

    // ---- scoreboards ------------------------------------------------------
    localparam RANGE = 1024;   // words per client, well inside each 19-bit bank
    reg [31:0] rom_exp  [0:RANGE-1];  reg rom_valid  [0:RANGE-1];
    reg [31:0] wram_exp [0:RANGE-1];  reg wram_valid [0:RANGE-1];
    integer i;
    initial for (i = 0; i < RANGE; i = i + 1) begin
        rom_valid[i]  = 1'b0;
        wram_valid[i] = 1'b0;
    end

    integer rom_checked = 0, rom_bad = 0, rom_ops = 0;
    integer wram_checked = 0, wram_bad = 0, wram_ops = 0;

    // ---- phase control ------------------------------------------------
    reg rom_enable = 0, wram_enable = 0;
    reg failed = 0;

    // ---- ROM driver: back-to-back ops whenever rom_enable is set -------
    integer rom_t0;
    integer rom_lat_sum = 0, rom_lat_n = 0;
    reg [31:0] rseed_rom = 32'hC0FFEE01;

    reg [18:0] rom_last_addr = 0;

    task rom_op;
        reg [18:0] a;
        reg [31:0] d;
        reg        wr;
        begin
            a  = rseed_rom[18:0];
            wr = rseed_rom[19] | ~rom_valid[a % RANGE];   // always write if never written
            d  = {rseed_rom[15:0], ~rseed_rom[15:0]};
            rseed_rom = rseed_rom * 32'h41C64E6D + 32'h3039;

            // #112 stress: 1 op in 3 deliberately re-hits the immediately
            // preceding op's address, back-to-back -- the write-after-read /
            // read-after-write-same-bank adjacency BANK_WRITE_DELAY exists to
            // protect (spec S4 open question #1), not left to chance.
            if (rseed_rom[21:20] == 2'b00) a = rom_last_addr;

            rom_addr_r  = a[18:0] % RANGE;
            rom_last_addr = rom_addr_r;
            rom_din_r  = d;
            rom_dqm_r  = 4'h0;
            rom_we_r   = wr;
            rom_t0     = cyc;
            rom_req_r  = ~rom_req_r;
            @(posedge clk);
            while (rom_ack !== rom_req_r) @(posedge clk);

            rom_ops = rom_ops + 1;
            rom_lat_sum = rom_lat_sum + (cyc - rom_t0);
            rom_lat_n   = rom_lat_n + 1;

            if (wr) begin
                rom_exp[rom_addr_r]   = d;
                rom_valid[rom_addr_r] = 1'b1;
            end else if (rom_valid[rom_addr_r]) begin
                rom_checked = rom_checked + 1;
                if (rom_dout !== rom_exp[rom_addr_r]) begin
                    rom_bad = rom_bad + 1;
                    $display("FAIL  ROM addr=%05h got=%08h exp=%08h (t=%0t)",
                             rom_addr_r, rom_dout, rom_exp[rom_addr_r], $time);
                end
            end
        end
    endtask

    initial begin
        while (1) begin
            while (!rom_enable) @(posedge clk);
            rom_op;
        end
    end

    // ---- WRAM driver: same shape, independent address stream + seed ----
    integer wram_t0;
    integer wram_lat_sum = 0, wram_lat_n = 0;
    reg [31:0] rseed_wram = 32'h5EED5EED;

    reg [18:0] wram_last_addr = 0;

    task wram_op;
        reg [18:0] a;
        reg [31:0] d;
        reg        wr;
        begin
            a  = rseed_wram[18:0];
            wr = rseed_wram[19] | ~wram_valid[a % RANGE];
            d  = {~rseed_wram[15:0], rseed_wram[15:0]};
            rseed_wram = rseed_wram * 32'h41C64E6D + 32'h3039;

            if (rseed_wram[21:20] == 2'b00) a = wram_last_addr;

            wram_addr_r  = a[18:0] % RANGE;
            wram_last_addr = wram_addr_r;
            wram_din_r  = d;
            wram_dqm_r  = 4'h0;
            wram_we_r   = wr;
            wram_t0     = cyc;
            wram_req_r  = ~wram_req_r;
            @(posedge clk);
            while (wram_ack !== wram_req_r) @(posedge clk);

            wram_ops = wram_ops + 1;
            wram_lat_sum = wram_lat_sum + (cyc - wram_t0);
            wram_lat_n   = wram_lat_n + 1;

            if (wr) begin
                wram_exp[wram_addr_r]   = d;
                wram_valid[wram_addr_r] = 1'b1;
            end else if (wram_valid[wram_addr_r]) begin
                wram_checked = wram_checked + 1;
                if (wram_dout !== wram_exp[wram_addr_r]) begin
                    wram_bad = wram_bad + 1;
                    $display("FAIL  WRAM addr=%05h got=%08h exp=%08h (t=%0t)",
                             wram_addr_r, wram_dout, wram_exp[wram_addr_r], $time);
                end
            end
        end
    endtask

    initial begin
        while (1) begin
            while (!wram_enable) @(posedge clk);
            wram_op;
        end
    end

    // ---- refresh-activity monitor -- prove refresh actually happens, not
    //      just that the fields exist unexercised.
    integer rom_refresh_n = 0, wram_refresh_n = 0;
    always @(posedge clk) begin
        if (dut.cas2_port == 2'd3 && dut.cas2_ba == 2'b00) rom_refresh_n  = rom_refresh_n + 1;
        if (dut.cas2_port == 2'd3 && dut.cas2_ba == 2'b01) wram_refresh_n = wram_refresh_n + 1;
    end

    // ---- global watchdog -----------------------------------------------
    integer wd = 0;
    always @(posedge clk) begin
        wd = wd + 1;
        if (wd > 2_000_000) begin
            $display("FAIL  global watchdog -- a phase never finished");
            $finish;
        end
    end

    task report_phase(input [127:0] name, input integer lat_sum, input integer lat_n);
        begin
            if (lat_n > 0)
                $display("  %0s: n=%0d avg=%0d.%02d clk_ram/access", name,
                          lat_n, lat_sum/lat_n, (lat_sum*100/lat_n)%100);
            else
                $display("  %0s: n=0 (no ops)", name);
        end
    endtask

    integer isolated_rom_avg100, isolated_wram_avg100;
    integer conc_rom_avg100, conc_wram_avg100;

    initial begin
        rstn = 0;
        repeat (10) @(posedge clk);
        rstn = 1;

        wd = 0;
        while (!ready && wd < 100000) @(posedge clk);
        if (!ready) begin $display("FAIL  ready never asserted"); $finish; end
        $display("INFO  init done at cyc=%0d", cyc);

        // ---- Phase A: ROM alone -------------------------------------
        rom_lat_sum = 0; rom_lat_n = 0;
        rom_enable = 1; wram_enable = 0;
        wait (rom_ops >= 400);
        rom_enable = 0;
        $display("PHASE A -- ROM alone:");
        report_phase("ROM", rom_lat_sum, rom_lat_n);
        isolated_rom_avg100 = (rom_lat_sum*100)/rom_lat_n;

        // ---- Phase B: WRAM alone -------------------------------------
        wram_lat_sum = 0; wram_lat_n = 0;
        wram_enable = 1; rom_enable = 0;
        wait (wram_ops >= 400);
        wram_enable = 0;
        $display("PHASE B -- WRAM alone:");
        report_phase("WRAM", wram_lat_sum, wram_lat_n);
        isolated_wram_avg100 = (wram_lat_sum*100)/wram_lat_n;

        // ---- Phase C: both concurrently, long enough to see several
        //      refresh intervals per bank (~2436 clk_ram each, S3) --------
        rom_lat_sum = 0; rom_lat_n = 0;
        wram_lat_sum = 0; wram_lat_n = 0;
        rom_refresh_n = 0; wram_refresh_n = 0;
        rom_enable = 1; wram_enable = 1;
        wait (rom_ops >= 4000 && wram_ops >= 4000);
        rom_enable = 0; wram_enable = 0;
        $display("PHASE C -- ROM + WRAM concurrently:");
        report_phase("ROM ", rom_lat_sum, rom_lat_n);
        report_phase("WRAM", wram_lat_sum, wram_lat_n);
        $display("  refresh completions this phase: rom=%0d wram=%0d", rom_refresh_n, wram_refresh_n);
        conc_rom_avg100  = (rom_lat_sum*100)/rom_lat_n;
        conc_wram_avg100 = (wram_lat_sum*100)/wram_lat_n;

        $display("============================================================");
        $display("RESULT rom_checked=%0d rom_bad=%0d wram_checked=%0d wram_bad=%0d",
                  rom_checked, rom_bad, wram_checked, wram_bad);
        $display("RESULT isolated_avg100: rom=%0d wram=%0d  concurrent_avg100: rom=%0d wram=%0d",
                  isolated_rom_avg100, isolated_wram_avg100, conc_rom_avg100, conc_wram_avg100);
        // #112 (2026-09-16): see sim/sdram_model.v's own header for why this
        // check exists -- a missing/misplaced auto-precharge bit went
        // undetected through three GAO rounds because no simulation ever
        // checked for an illegal re-ACTIVATE of a still-open bank.
        $display("RESULT activate_while_open_violations=%0d (sdram_model.v protocol check)",
                  mem.activate_while_open_violations);

        if (rom_bad == 0 && wram_bad == 0 && rom_checked > 0 && wram_checked > 0
            && rom_refresh_n > 0 && wram_refresh_n > 0
            && conc_rom_avg100  < (isolated_rom_avg100  * 13 / 10)
            && conc_wram_avg100 < (isolated_wram_avg100 * 13 / 10)
            && mem.activate_while_open_violations == 0)
            $display("PASS  no corruption; both banks refreshed; concurrent per-client latency within 1.3x of isolated (interleaved, not serialised); no protocol violations");
        else if (mem.activate_while_open_violations > 0)
            $display("FAIL  ACTIVATE-while-open protocol violations reproduced in sim -- see PROTOCOL VIOLATION lines above");
        else
            $display("FAIL  see lines above");
        $finish;
    end

endmodule
