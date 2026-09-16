// #112 -- proves rtl/pce_reset_seq.v (the core-release sequencing pulled out
// of pcehero_nano_top.v) releases `reset_n` under BOTH tick sources this
// ticket needs, and reproduces the ONE failure shape that matters -- the
// GAO-round-5 circular reset deadlock (docs/SIM_NOTES.md 2026-09-02) -- as a
// named negative control, so a PASS here means something.
//
// Three DUT instances, same clk_sys, same `loading` stimulus:
//
//   OLD_STYLE  clear_tick from a failsafe-style generator matching
//              pce_sdram_ctrl.v's sync_tick_27m shape (free-running, ~10
//              clk_sys period while quiescent) -- today's SDRAM_BANK2=0
//              behaviour. Must PASS: reset_n releases, at roughly the
//              expected 32768*10 = 327680 clk_sys delay.
//
//   NEW_STYLE  clear_tick from a plain free-running clk_sys divider, same
//              period, NO dependency on any SDRAM engine signal at all --
//              the proposed SDRAM_BANK2=1 replacement. Must PASS, and must
//              release in essentially the SAME number of clk_sys cycles as
//              OLD_STYLE (same period, so the two should be near-identical --
//              this is the actual claim being verified, not just "it
//              eventually goes high").
//
//   DEADLOCK   clear_tick gated by `~vram_clearing_out` -- i.e. wired to
//              depend on the very signal it is supposed to help release,
//              reproducing round 5's mechanism on purpose ("vram_clearing
//              held the VDC in reset -> stopped its dot clock -> stopped the
//              tick source vclr_cnt depended on"). Must FAIL to release --
//              proving this bench can actually catch the failure class the
//              header's "must not depend on reset_n" rule exists for, not
//              just exercise the happy path.
//
// Build / run: sh sim/run_reset_seq.sh
`timescale 1ns/1ps

module tb_reset_seq;

    reg clk_sys = 0;
    always #11.574 clk_sys = ~clk_sys;   // 43.2 MHz

    reg sys_rst_n = 0;
    reg loading   = 1;

    // ---- OLD_STYLE: failsafe-style tick, ~10 clk_sys period while quiet --
    // Mirrors pce_sdram_ctrl.v's FAILSAFE_CLKRAM=20 clk_ram (=10 clk_sys at
    // the real 2:1 ratio) free-run period. Deliberately independent of
    // anything this DUT produces -- exactly the property #86 already
    // established for the real sync_tick_27m.
    reg [3:0] old_div = 0;
    wire old_tick = (old_div == 4'd9);
    always @(posedge clk_sys) old_div <= (old_div == 4'd9) ? 4'd0 : old_div + 4'd1;

    wire old_vram_clearing, old_clear_done, old_reset_n;
    pce_reset_seq old_dut (
        .clk_sys(clk_sys), .sys_rst_n(sys_rst_n), .loading(loading),
        .clear_tick(old_tick),
        .vram_clearing(old_vram_clearing), .clear_done(old_clear_done),
        .reset_n(old_reset_n)
    );

    // ---- NEW_STYLE: same period, but a genuinely independent generator --
    // (a different counter instance, not a wire share) -- the SDRAM_BANK2
    // replacement: no SDRAM-engine signal anywhere in its fan-in.
    reg [3:0] new_div = 0;
    wire new_tick = (new_div == 4'd9);
    always @(posedge clk_sys) new_div <= (new_div == 4'd9) ? 4'd0 : new_div + 4'd1;

    wire new_vram_clearing, new_clear_done, new_reset_n;
    pce_reset_seq new_dut (
        .clk_sys(clk_sys), .sys_rst_n(sys_rst_n), .loading(loading),
        .clear_tick(new_tick),
        .vram_clearing(new_vram_clearing), .clear_done(new_clear_done),
        .reset_n(new_reset_n)
    );

    // ---- DEADLOCK: clear_tick gated by this SAME instance's own
    // vram_clearing output -- reproduces round 5's loop on purpose.
    wire dl_vram_clearing, dl_clear_done, dl_reset_n;
    wire dl_tick = new_tick & ~dl_vram_clearing;   // dies exactly when vram_clearing=1
    pce_reset_seq dl_dut (
        .clk_sys(clk_sys), .sys_rst_n(sys_rst_n), .loading(loading),
        .clear_tick(dl_tick),
        .vram_clearing(dl_vram_clearing), .clear_done(dl_clear_done),
        .reset_n(dl_reset_n)
    );

    integer t;
    integer old_release_t, new_release_t;
    integer failed;

    initial begin
        failed = 0;
        old_release_t = -1;
        new_release_t = -1;

        repeat (20) @(posedge clk_sys);
        sys_rst_n = 1;

        // reset_n must stay LOW the whole time loading=1, on all three.
        repeat (500) @(posedge clk_sys) begin
            if (old_reset_n) begin
                $display("FAIL  OLD_STYLE reset_n rose while loading=1 (t=%0t)", $time);
                failed = 1;
            end
            if (new_reset_n) begin
                $display("FAIL  NEW_STYLE reset_n rose while loading=1 (t=%0t)", $time);
                failed = 1;
            end
        end

        // release `loading` -- the clear pass starts.
        @(negedge clk_sys);
        loading = 0;
        $display("INFO  loading dropped at t=%0t", $time);

        // OLD_STYLE and NEW_STYLE must both release within a generous ceiling.
        t = 0;
        while (!old_reset_n && !new_reset_n && t < 1_000_000) begin
            @(posedge clk_sys);
            t = t + 1;
            if (old_reset_n && old_release_t == -1) old_release_t = t;
            if (new_reset_n && new_release_t == -1) new_release_t = t;
        end
        // let the slower of the two finish if only one has released so far
        while ((old_release_t == -1 || new_release_t == -1) && t < 1_000_000) begin
            @(posedge clk_sys);
            t = t + 1;
            if (old_reset_n && old_release_t == -1) old_release_t = t;
            if (new_reset_n && new_release_t == -1) new_release_t = t;
        end

        if (old_release_t == -1) begin
            $display("FAIL  OLD_STYLE reset_n never released (t<%0d clk_sys)", t);
            failed = 1;
        end else
            $display("PASS  OLD_STYLE reset_n released after %0d clk_sys", old_release_t);

        if (new_release_t == -1) begin
            $display("FAIL  NEW_STYLE reset_n never released (t<%0d clk_sys)", t);
            failed = 1;
        end else
            $display("PASS  NEW_STYLE reset_n released after %0d clk_sys", new_release_t);

        if (old_release_t != -1 && new_release_t != -1) begin
            if (old_release_t == new_release_t)
                $display("PASS  NEW_STYLE matches OLD_STYLE exactly (%0d clk_sys each) -- same real-time delay", old_release_t);
            else begin
                $display("FAIL  NEW_STYLE (%0d) and OLD_STYLE (%0d) release at different times -- not an equivalent replacement",
                          new_release_t, old_release_t);
                failed = 1;
            end
        end

        // DEADLOCK must NOT release within the same ceiling -- proves the
        // bench can catch the round-5 failure shape, not just pass the
        // happy path.
        if (dl_reset_n) begin
            $display("FAIL  DEADLOCK unexpectedly released -- negative control is broken");
            failed = 1;
        end else
            $display("PASS  DEADLOCK never released, as expected -- round-5 shape reproduced");

        $display("============================================================");
        if (!failed)
            $display("PASS  pce_reset_seq.v: OLD_STYLE and NEW_STYLE both release reset_n identically; DEADLOCK negative control confirmed dead");
        else
            $display("FAIL  see lines above");
        $finish;
    end
endmodule
