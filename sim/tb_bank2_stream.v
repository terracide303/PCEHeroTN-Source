// #112 -- targeted repro bench for rtl/pce_sdram_bank2.v: reproduce, in
// simulation, the EXACT client access shape rtl/pcehero_sdtest2_top.v used on
// hardware (2026-09-15) when BOTH soaks (BANK_WRITE_DELAY=12 and =28) came
// back with near-100% read corruption and GAO round 20 named the mechanism:
// real ROM/WRAM client accesses (port tag stays ROM/WRAM, never REFR) landing
// on the WRONG ROW -- the SAME wrong row shared by both banks
// (docs/captures/r20_plan.md "The capture -- CONFIRMED").
//
// WHY A NEW BENCH, NOT MORE OF sim/tb_bank2.v
// ---------------------------------------------------------------------------
// tb_bank2.v already passed clean (0/0 bad, both banks refreshed) under
// RANDOMISED traffic across a 1024-word (4-row) window with reads/writes
// interleaved per op. The hardware harness that actually failed is a
// completely different shape: fully SEQUENTIAL monotonic addressing across a
// much wider row range, write-the-whole-range-once then read-that-same-range
// FOREVER in a loop, BOTH clients free-running back-to-back with zero idle
// cycles, from the moment `ready` goes high -- never exercised here before.
// If the bug is a logic/sequencing defect (not a real silicon timing margin,
// which this behavioural model cannot represent anyway -- bank_interleave_
// spec.md S6), a real bug should reproduce on THIS shape in a functional sim
// exactly as well as on hardware; if it does NOT reproduce, that is itself a
// finding (points at real silicon timing/electrical, not RTL logic).
//
// THE CHECK -- the same method GAO round 20 used on the physical bus, applied
// to the DUT's own internal signals instead of a logic-analyzer capture:
// every ACTIVATE, while this bench's own client address is still outstanding
// (unchanged since the client holds it stable until ack -- the same contract
// the DUT's port comment documents), snapshot which row rode out on sd_addr,
// tagged by ras1_port, and compare it against the row bits of the address the
// bench-side client believes is currently in flight. A genuine desync between
// the tag and the row -- exactly what r20_plan.md's open question describes
// -- fails LOUDLY here, at the RTL signal level, under full sim visibility
// (no GAO attach failures, no synthesis pruning, no LED saturation).
//
// Build / run: sh sim/run_bank2_stream.sh
`timescale 1ns/1ps
// #227: `define CL3 runs the engine + model at CAS latency 3 (and, in the
// clk_sys benches, clk_ram at 129.6 MHz / 3:1). Default = CL2, as shipped.
`ifdef CL3
  `define B2_CL 3
`else
  `define B2_CL 2
`endif

module tb_bank2_stream;

    // clk_ram at the REAL golden-sample rate (#14, 2026-09-20: raised
    // 86.4->129.6 MHz, 3:1 to clk_sys via rPLL's CLKOUTD3, clk_sys unchanged
    // at 43.2) -- not tb_bank2.v's 78.0 MHz placeholder.
    reg clk = 0, rstn = 0;
    always #3.858025 clk = ~clk;   // 129.6 MHz

    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    // ---- DUT ports ------------------------------------------------------
    reg  [18:0] rom_addr = 0,  wram_addr = 0;
    reg  [31:0] rom_din,       wram_din;
    wire [31:0] rom_dout,      wram_dout;
    reg         rom_req = 0,   wram_req = 0;
    reg         rom_we,        wram_we;
    wire        rom_ack,       wram_ack;
    wire        ready;

    wire [31:0] sd_data;
    wire [10:0] sd_addr;
    wire [3:0]  sd_dqm;
    wire [1:0]  sd_ba;
    wire        sd_cke, sd_cs, sd_we, sd_ras, sd_cas;

    // Same defaults as pcehero_sdtest2_top.v's FIRST hardware soak
    // (build 768b8bf, docs/SDRAM_PORT.md 2026-09-15) -- BANK_WRITE_DELAY=12,
    // the un-tuned module default, now at the real 129.6 MHz clk_ram (#14).
    pce_sdram_bank2 #(
        .RAM_CLOCK_SPEED(129_600_000), .CAS_LAT(`B2_CL),
        .BANK_WRITE_DELAY(12)
    ) dut (
        .clk(clk), .reset_n(rstn), .ready(ready),
        .rom_addr(rom_addr), .rom_din(rom_din), .rom_dout(rom_dout),
        .rom_dqm(4'h0), .rom_req(rom_req), .rom_we(rom_we), .rom_ack(rom_ack),
        .wram_addr(wram_addr), .wram_din(wram_din), .wram_dout(wram_dout),
        .wram_dqm(4'h0), .wram_req(wram_req), .wram_we(wram_we), .wram_ack(wram_ack),
        .sd_data(sd_data), .sd_addr(sd_addr), .sd_dqm(sd_dqm), .sd_ba(sd_ba),
        .sd_cke(sd_cke), .sd_cs(sd_cs), .sd_we(sd_we), .sd_ras(sd_ras), .sd_cas(sd_cas)
    );

    sdram_model #(.BURST_LEN(2), .CAS_LAT(`B2_CL)) mem (
        .clk(clk), .dq(sd_data), .addr(sd_addr), .dqm(sd_dqm), .ba(sd_ba),
        .cs_n(sd_cs), .ras_n(sd_ras), .cas_n(sd_cas), .we_n(sd_we)
    );

    // ---- ROW/TAG checker -- the exact mechanism GAO round 20 read on
    // silicon, applied to the DUT's own internal signals. Reads dut.* the
    // same idiom sim/tb_bank2.v's own refresh monitor already uses (settled
    // pre-edge register values -- standard for this file's testbench style,
    // and equivalent to what a real logic analyzer samples).
    localparam CMD_ACTIVE = 3'b011;
    localparam PORT_ROM = 2'd1, PORT_WRAM = 2'd2;

    // ---- ACTIVATE-to-ACTIVATE spacing monitor -- docs/PLAN.md 2026-09-14
    // (the Part 3 research note on sdram_amr.sv) records that Robinson's own
    // reference "launches limited to alternate cycles (tRRD)" -- a real
    // SDRAM electrical constraint (minimum spacing between ACTIVATE commands,
    // including to DIFFERENT banks) this behavioural sdram_model.v does not
    // enforce or check. This bench cannot validate whether the spacing this
    // RTL actually produces MEETS the real chip's tRRD in nanoseconds (rung 1,
    // no datasheet for the on-package SDRAM vendored here) -- but it CAN
    // measure, empirically rather than by hand-tracing the pipeline, the
    // minimum cycle gap this FSM's structure actually produces between two
    // ACTIVATE commands, which is a property of the logic, not the chip.
    integer last_activate_cyc = -1;
    integer min_activate_gap = -1;
    always @(posedge clk) begin
        if (dut.sd_cmd == CMD_ACTIVE) begin
            if (last_activate_cyc != -1) begin
                if (min_activate_gap == -1 || (cyc - last_activate_cyc) < min_activate_gap)
                    min_activate_gap = cyc - last_activate_cyc;
            end
            last_activate_cyc = cyc;
        end
    end

    integer row_mismatch_rom = 0, row_mismatch_wram = 0;
    always @(posedge clk) begin
        if (dut.sd_cmd == CMD_ACTIVE) begin
            if (dut.ras1_port == PORT_ROM && dut.sd_addr !== rom_addr[18:8]) begin
                row_mismatch_rom = row_mismatch_rom + 1;
                $display("ROW-MISMATCH ROM  activate_row=%03h expected_row=%03h client_addr=%05h cyc=%0d",
                          dut.sd_addr, rom_addr[18:8], rom_addr, cyc);
            end
            if (dut.ras1_port == PORT_WRAM && dut.sd_addr !== wram_addr[18:8]) begin
                row_mismatch_wram = row_mismatch_wram + 1;
                $display("ROW-MISMATCH WRAM activate_row=%03h expected_row=%03h client_addr=%05h cyc=%0d",
                          dut.sd_addr, wram_addr[18:8], wram_addr, cyc);
            end
        end
    end

    // ---- ROM channel -- identical FSM shape to
    // rtl/pcehero_sdtest2_top.v's tstate_rom: write the whole RANGE once,
    // then read it forever, same address-derived pattern + constant.
    localparam [18:0] RANGE     = 19'd4096;  // 16 rows -- crosses many
                                              // refresh intervals per pass
                                              // (~2699 clk_ram/refresh at
                                              // 86.4 MHz per refresh_schedule's
                                              // own arithmetic, ~16 clk_ram/
                                              // access isolated -- S3/
                                              // tb_bank2.v's own measurement).
    localparam [18:0] LAST_ADDR = RANGE - 1'b1;

    localparam T_IDLE=3'd0, T_WR=3'd1, T_WRACK=3'd2, T_RD=3'd3, T_RDACK=3'd4;

    wire [31:0] rom_pattern  = {rom_addr,  rom_addr[12:0]}  ^ 32'hA5A5A5A5;
    wire [31:0] wram_pattern = {wram_addr, wram_addr[12:0]} ^ 32'h5A5A5A5A;

    reg ack_d_rom = 0;
    always @(posedge clk) ack_d_rom <= rom_ack;
    wire ack_edge_rom = (rom_ack != ack_d_rom);

    reg [2:0] tstate_rom = T_IDLE;
    integer rom_checked = 0, rom_bad = 0, rom_passes = 0;

    always @(posedge clk) begin
        if (!rstn) begin
            tstate_rom <= T_IDLE;
            rom_req <= 1'b0; rom_we <= 1'b0; rom_addr <= 19'd0;
        end else case (tstate_rom)
            T_IDLE: if (ready) begin rom_addr <= 19'd0; tstate_rom <= T_WR; end
            T_WR: begin
                rom_din <= rom_pattern; rom_we <= 1'b1; rom_req <= ~rom_req;
                tstate_rom <= T_WRACK;
            end
            T_WRACK: if (ack_edge_rom) begin
                if (rom_addr == LAST_ADDR) begin rom_addr <= 19'd0; tstate_rom <= T_RD; end
                else begin rom_addr <= rom_addr + 1'b1; tstate_rom <= T_WR; end
            end
            T_RD: begin rom_we <= 1'b0; rom_req <= ~rom_req; tstate_rom <= T_RDACK; end
            T_RDACK: if (ack_edge_rom) begin
                if (rom_dout !== rom_pattern) begin
                    rom_bad = rom_bad + 1;
                    $display("FAIL  ROM addr=%05h got=%08h exp=%08h cyc=%0d",
                              rom_addr, rom_dout, rom_pattern, cyc);
                end
                rom_checked = rom_checked + 1;
                if (rom_addr == LAST_ADDR) begin
                    rom_passes = rom_passes + 1; rom_addr <= 19'd0; tstate_rom <= T_RD;
                end else begin rom_addr <= rom_addr + 1'b1; tstate_rom <= T_RD; end
            end
            default: tstate_rom <= T_IDLE;
        endcase
    end

    // ---- WRAM channel -- identical shape, independent, own constant.
    reg ack_d_wram = 0;
    always @(posedge clk) ack_d_wram <= wram_ack;
    wire ack_edge_wram = (wram_ack != ack_d_wram);

    reg [2:0] tstate_wram = T_IDLE;
    integer wram_checked = 0, wram_bad = 0, wram_passes = 0;

    always @(posedge clk) begin
        if (!rstn) begin
            tstate_wram <= T_IDLE;
            wram_req <= 1'b0; wram_we <= 1'b0; wram_addr <= 19'd0;
        end else case (tstate_wram)
            T_IDLE: if (ready) begin wram_addr <= 19'd0; tstate_wram <= T_WR; end
            T_WR: begin
                wram_din <= wram_pattern; wram_we <= 1'b1; wram_req <= ~wram_req;
                tstate_wram <= T_WRACK;
            end
            T_WRACK: if (ack_edge_wram) begin
                if (wram_addr == LAST_ADDR) begin wram_addr <= 19'd0; tstate_wram <= T_RD; end
                else begin wram_addr <= wram_addr + 1'b1; tstate_wram <= T_WR; end
            end
            T_RD: begin wram_we <= 1'b0; wram_req <= ~wram_req; tstate_wram <= T_RDACK; end
            T_RDACK: if (ack_edge_wram) begin
                if (wram_dout !== wram_pattern) begin
                    wram_bad = wram_bad + 1;
                    $display("FAIL  WRAM addr=%05h got=%08h exp=%08h cyc=%0d",
                              wram_addr, wram_dout, wram_pattern, cyc);
                end
                wram_checked = wram_checked + 1;
                if (wram_addr == LAST_ADDR) begin
                    wram_passes = wram_passes + 1; wram_addr <= 19'd0; tstate_wram <= T_RD;
                end else begin wram_addr <= wram_addr + 1'b1; tstate_wram <= T_RD; end
            end
            default: tstate_wram <= T_IDLE;
        endcase
    end

    // ---- refresh-activity monitor -- same idiom as tb_bank2.v, proves
    // refresh genuinely fires during this run (not just theoretically). Also
    // the ground truth for the staleness check below: last_*_refresh_cyc
    // tracks real elapsed time since each bank's last ACTUAL completion.
    integer rom_refresh_n = 0, wram_refresh_n = 0;
    integer last_rom_refresh_cyc = 0, last_wram_refresh_cyc = 0;
    integer max_gap_rom = 0, max_gap_wram = 0;
    always @(posedge clk) begin
        if (dut.cas2_port == 2'd3 && dut.cas2_ba == 2'b00) begin
            rom_refresh_n  = rom_refresh_n + 1;
            if (last_rom_refresh_cyc > 0 && (cyc - last_rom_refresh_cyc) > max_gap_rom)
                max_gap_rom = cyc - last_rom_refresh_cyc;
            last_rom_refresh_cyc = cyc;
        end
        if (dut.cas2_port == 2'd3 && dut.cas2_ba == 2'b01) begin
            wram_refresh_n = wram_refresh_n + 1;
            if (last_wram_refresh_cyc > 0 && (cyc - last_wram_refresh_cyc) > max_gap_wram)
                max_gap_wram = cyc - last_wram_refresh_cyc;
            last_wram_refresh_cyc = cyc;
        end
    end

    // ---- #123: ground-truth REFRESH bank-tag checker -----------------------
    // The theory: `cas2_ba` (our extra pipeline stage, added so cas2_port and
    // the bank tag are read at matching pipeline depth -- rtl/pce_sdram_bank2.v's
    // own header comment on this) could still be overwritten by a LATER
    // transaction's `ras_ba` before an EARLIER refresh transaction's `cas2_port`
    // reaches the CAS2 stage, under sustained back-to-back dispatch to the
    // OTHER bank -- mistagging which bank's refresh_schedule instance sees its
    // own completion. The reference (source/turbografx16_fpga/sdram_amr.sv)
    // has the exact same structural shape (a HELD `cas_ba`, no second pipeline
    // register) -- diffed directly, not assumed (`grep -n cas_ba` both files).
    //
    // A ground truth independent of cas_ba/cas2_ba entirely: `sd_ba` is set
    // UNAMBIGUOUSLY the same cycle `ras1_port` becomes PORT_REFRESH (the
    // RAS-pick block sets both in the same branch -- rtl/pce_sdram_bank2.v
    // :459-480), so capturing sd_ba at that exact moment tags THIS SPECIFIC
    // refresh transaction's real bank, before either cas_ba or cas2_ba could
    // possibly have been touched by it. Queued (not a fixed-depth shift
    // register) so this is robust to getting the exact pipeline depth wrong by
    // hand -- FIFO order must hold regardless: a refresh transaction that
    // enters PORT_REFRESH order N must be the one whose ba is checked when
    // PORT_REFRESH reaches cas2 for the Nth time. Checked against BOTH
    // `cas2_ba` (what we actually ship) and the raw `cas_ba` (what the
    // reference's own unmodified approach would have compared) -- the second
    // check tells us whether our extra pipeline stage helped, changed nothing,
    // or made this worse, not just whether it works.
    localparam [1:0] PORT_REFRESH = 2'd3;
    reg [1:0] gt_ba_q [0:31];
    integer   gt_wr = 0, gt_rd = 0;
    integer   tag_checked = 0, tag_mismatch_cas2ba = 0, tag_mismatch_rawcasba = 0;
    integer   tag_phantom = 0;

    always @(posedge clk) begin
        if (dut.ras1_port == PORT_REFRESH) begin
            gt_ba_q[gt_wr[4:0]] <= dut.sd_ba;
            gt_wr = gt_wr + 1;
        end
        if (dut.cas2_port == PORT_REFRESH) begin
            if (gt_rd < gt_wr) begin
                if (gt_ba_q[gt_rd[4:0]] !== dut.cas2_ba) begin
                    tag_mismatch_cas2ba = tag_mismatch_cas2ba + 1;
                    $display("REFRESH-TAG-MISMATCH(cas2_ba) expected_ba=%b got_cas2_ba=%b cyc=%0d",
                              gt_ba_q[gt_rd[4:0]], dut.cas2_ba, cyc);
                end
                if (gt_ba_q[gt_rd[4:0]] !== dut.cas_ba) begin
                    tag_mismatch_rawcasba = tag_mismatch_rawcasba + 1;
                    $display("REFRESH-TAG-MISMATCH(raw cas_ba, reference shape) expected_ba=%b got_cas_ba=%b cyc=%0d",
                              gt_ba_q[gt_rd[4:0]], dut.cas_ba, cyc);
                end
                tag_checked = tag_checked + 1;
                gt_rd = gt_rd + 1;
            end else begin
                tag_phantom = tag_phantom + 1;
                $display("REFRESH-TAG-PHANTOM cas2_port==PORT_REFRESH with no matching RAS-stage pick queued, cyc=%0d", cyc);
            end
        end
    end

    // ---- #123: refresh staleness monitor, real elapsed time -----------------
    // Directly checks the failure mode #123 names: a bank's refresh staying
    // stuck (never actually completing) across MULTIPLE TICKS_PER_REFRESH
    // periods -- the observable symptom if a mistagged `refreshing` pulse
    // keeps crediting the WRONG bank's refresh_schedule instance while the
    // right one never gets told it completed.
    //
    // First attempt checked `need_refresh_r` at the exact TICKS_PER_REFRESH
    // wrap boundary and fired on EVERY period (41/41) -- turned out to be the
    // NORMAL case under this saturated-traffic test, not a bug: FORCE_TIME
    // (TICKS_PER_REFRESH-4) forces the refresh right at the deadline when the
    // bank stays busy with real client traffic almost the whole period, so
    // `need_refresh_r` legitimately reads 1 right at the boundary and clears
    // a cycle or two later -- tight by design, not stuck. Real elapsed time
    // since each bank's LAST ACTUAL completion (the refresh-activity monitor
    // above, ground truth already used for rom_refresh_n/wram_refresh_n) is
    // the correct measure: only flag a gap of more than 2 full
    // TICKS_PER_REFRESH periods with no completion at all, which #123's own
    // wording means ("staying stuck across multiple periods"), not "cut it
    // close once." max_gap_rom/max_gap_wram (the refresh-activity monitor
    // above) already measure exactly this in real elapsed cycles between
    // consecutive real completions -- checked against 2x TICKS_PER_REFRESH in
    // the final report below, no separate tracking needed here.
    integer TPR = dut.refresh_rom.TICKS_PER_REFRESH;   // same for both instances (same ROWBITS)

    // ---- run until each channel has completed several full read passes
    // over RANGE (several refresh intervals each, given the ratio above) --
    // the hardware failure was ~100% of reads wrong from the very first
    // pass, so this generously outlasts it.
    integer wd = 0;
    localparam PASSES_TARGET = 3;

    // ---- slice-index check, #112 2026-09-15 "rom_addr's own wiring" step --
    // SDRAM_PORT.md's LIVE TASK named the CAS_WIDTH/RAS_WIDTH slice at
    // pce_sdram_bank2.v:294-295 as the one row-source never directly measured
    // (client address and refresh counter were both cleared by GAO round 21).
    // Printed straight from the DUT's own localparams and worked against the
    // hardware harness's real LAST_ADDR (19'h7FFFF, rtl/pcehero_sdtest2_top.v)
    // rather than re-typed by hand, so a stale comment here can't drift from
    // what the RTL actually elaborates to.
    initial begin
        $display("SLICE-CHECK RAS_WIDTH=%0d CAS_WIDTH=%0d (sum=%0d, rom_addr is [18:0], 19 bits)",
                  dut.RAS_WIDTH, dut.CAS_WIDTH, dut.RAS_WIDTH + dut.CAS_WIDTH);
        $display("SLICE-CHECK rom_addr[18:CAS_WIDTH]=[18:%0d] (%0d bits) rom_addr[CAS_WIDTH-1:0]=[%0d:0] (%0d bits)",
                  dut.CAS_WIDTH, 19 - dut.CAS_WIDTH, dut.CAS_WIDTH - 1, dut.CAS_WIDTH);
        $display("SLICE-CHECK worked example addr=19'h7FFFF (hardware LAST_ADDR): row=%03h col=%02h",
                  19'h7FFFF >> dut.CAS_WIDTH, 19'h7FFFF & ((1 << dut.CAS_WIDTH) - 1));
        $display("SLICE-CHECK confirmed against pce_sdram_ctrl.v's own proven instantiation of source/nanomig/sdram.sv: .RAS_WIDTH(11), .CAS_WIDTH(8) -- same numbers, same chip, hardware-run.");
    end

    initial begin
        rstn = 0;
        repeat (10) @(posedge clk);
        rstn = 1;

        wd = 0;
        while (!ready && wd < 100000) begin @(posedge clk); wd = wd + 1; end
        if (!ready) begin $display("FAIL  ready never asserted"); $finish; end
        $display("INFO  init done at cyc=%0d", cyc);

        wd = 0;
        while (!(rom_passes >= PASSES_TARGET && wram_passes >= PASSES_TARGET) && wd < 5_000_000) begin
            @(posedge clk); wd = wd + 1;
        end

        $display("============================================================");
        $display("RESULT rom_checked=%0d rom_bad=%0d rom_passes=%0d  wram_checked=%0d wram_bad=%0d wram_passes=%0d",
                  rom_checked, rom_bad, rom_passes, wram_checked, wram_bad, wram_passes);
        $display("RESULT row_mismatch_rom=%0d row_mismatch_wram=%0d  refresh completions: rom=%0d wram=%0d",
                  row_mismatch_rom, row_mismatch_wram, rom_refresh_n, wram_refresh_n);
        $display("RESULT min_activate_gap=%0d clk_ram cycles (this RTL's own structural minimum, not a datasheet check)",
                  min_activate_gap);
        // #112 (2026-09-16): sdram_model.v's own protocol checker -- catches a
        // missing/misplaced auto-precharge (CMD_ACTIVE to a bank still open),
        // the exact class of bug that reproduced on every real hardware soak
        // this ticket ran while every check above stayed clean.
        $display("RESULT activate_while_open_violations=%0d (sdram_model.v protocol check)",
                  mem.activate_while_open_violations);
        // #123
        $display("RESULT #123 refresh-tag: tag_checked=%0d tag_mismatch_cas2ba=%0d tag_mismatch_rawcasba=%0d tag_phantom=%0d  TICKS_PER_REFRESH=%0d",
                  tag_checked, tag_mismatch_cas2ba, tag_mismatch_rawcasba, tag_phantom, TPR);
        $display("RESULT #123 refresh-staleness: max_gap_rom=%0d max_gap_wram=%0d clk_ram cycles between consecutive real completions (TICKS_PER_REFRESH=%0d, flag threshold=%0d)",
                  max_gap_rom, max_gap_wram, TPR, 2*TPR);

        if (rom_bad == 0 && wram_bad == 0 && row_mismatch_rom == 0 && row_mismatch_wram == 0
            && rom_passes >= PASSES_TARGET && wram_passes >= PASSES_TARGET
            && rom_refresh_n > 0 && wram_refresh_n > 0
            && mem.activate_while_open_violations == 0
            && tag_checked > 0 && tag_mismatch_cas2ba == 0 && tag_phantom == 0
            && max_gap_rom <= 2*TPR && max_gap_wram <= 2*TPR)
            $display("PASS  no corruption, no row/tag desync, both banks refreshed repeatedly under the exact sdtest2 access shape, no protocol violations, #123's refresh-tag theory NOT reproduced (cas2_ba stayed correct every time, no bank ever went stale)");
        else if (rom_bad > 0 || wram_bad > 0)
            $display("FAIL  data corruption reproduced in sim -- see FAIL lines above");
        else if (row_mismatch_rom > 0 || row_mismatch_wram > 0)
            $display("FAIL  row/tag desync reproduced in sim -- see ROW-MISMATCH lines above");
        else if (mem.activate_while_open_violations > 0)
            $display("FAIL  ACTIVATE-while-open protocol violations reproduced in sim -- see PROTOCOL VIOLATION lines above");
        else if (tag_mismatch_cas2ba > 0 || tag_phantom > 0)
            $display("FAIL  #123 CONFIRMED: cas2_ba mistagged which bank's refresh completed -- see REFRESH-TAG-MISMATCH/PHANTOM lines above");
        else if (max_gap_rom > 2*TPR || max_gap_wram > 2*TPR)
            $display("FAIL  #123 CONFIRMED: a bank's refresh went stale across multiple TICKS_PER_REFRESH periods -- see max_gap above");
        else if (tag_checked == 0)
            $display("FAIL  watchdog/coverage shortfall -- no REFRESH transaction ever reached cas2 in this run, #123 not actually exercised");
        else
            $display("FAIL  watchdog/coverage shortfall, not a DUT failure -- see lines above");
        $finish;
    end

endmodule
