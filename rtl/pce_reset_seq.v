//
// pce_reset_seq.v
//
// #112 -- the core-release sequencing pulled out of rtl/pcehero_nano_top.v
// (verbatim logic, not a rewrite) so it can be driven by EITHER SDRAM engine's
// own tick and tested standalone. Was inline: `vclr_cnt` / `vram_clearing` /
// `reset_n` at pcehero_nano_top.v ~180-339.
//
// WHY THIS EXISTS NOW: pce_sdram_ctrl.v exports `sync_tick_27m`, a clk_sys tick
// derived from its own `sync` pulse (failsafe-backed so it free-runs even while
// the core is held in reset -- see that file's header and #86/#24).
// `pce_sdram_bank2.v` is free-running by design and has NO equivalent pulse --
// it has no `sync`/`video_ce` input at all (its own header, "FREE-RUNNING BY
// DESIGN"). Wiring it into pcehero_nano_top.v naively would leave `vclr_cnt`
// (which only advances on that tick) stuck at 0 forever, `vram_clearing` stuck
// high forever, and `reset_n` never released -- a full non-boot. This EXACT
// failure shape (a circular reset deadlock through this same counter) already
// happened once, GAO round 5, docs/SIM_NOTES.md 2026-09-02: `vram_clearing`
// held the VDC in reset -> stopped its dot clock -> stopped the tick source
// `vclr_cnt` depended on -> `vclr_cnt` never reached 32768 -> `vram_clearing`
// never cleared. #86 broke that specific loop by switching the tick to
// `pce_sdram_ctrl`'s own failsafe-backed `sync`, which does not depend on
// `video_ce`/the core being released. Any NEW tick source for a different
// engine must keep that same property: it must not depend, even transitively,
// on `reset_n`/`vram_clearing`/anything gated by them.
//
// WHAT THE CLEAR PASS ACTUALLY DOES TODAY, under the real build's own config
// (VRAM_BRAM=1, pcehero_nano_top.v's own localparam): pcehero_nano_top.v still
// forces `vram_write` high into pce_sdram_ctrl's chipset port for the whole
// pass (`vram_clearing ? 1'b1 : (VRAM_BRAM ? 1'b0 : vram_we_r)`), writing
// 32768 words into SDRAM's old VRAM_BASE region -- but the VDC's actual VRAM
// read path is switched to block RAM (`vram_dout_sdram` is only muxed into
// `vram_dout` when `!VRAM_BRAM`, same file). So on the shipping build this
// pass writes into SDRAM that nothing ever reads back; its only surviving job
// is pacing a ~6-12 ms delay (`docs/PORT_PLAN.md`'s own comment on this
// mechanism) before the core is released, not initialising anything. That is
// why a plain free-running `clear_tick` -- with no data-path connection to
// either SDRAM engine at all -- is a faithful replacement for the
// SDRAM_BANK2 path: there is no longer any real data dependency on the tick
// SOURCE, only on it eventually, reliably, pulsing 32768 times.
//
// This module changes NOTHING for the existing SDRAM_BANK2=0 path: the logic
// below is a verbatim transcription of what pcehero_nano_top.v already runs,
// just given a name and a testbench. `sh sim/run_reset_seq.sh` exercises it
// standalone against BOTH a failsafe-style tick (matching today's behaviour)
// and a plain free-running one (the SDRAM_BANK2 replacement), plus a negative
// control that reproduces round 5's circular-deadlock shape on purpose, to
// show what the "must not depend on reset_n" property above is actually
// protecting against.
//
`default_nettype none

module pce_reset_seq (
    input  wire        clk_sys,
    input  wire        sys_rst_n,
    input  wire        loading,       // holds the whole sequence at rest during the ROM copy
    input  wire        clear_tick,    // one pulse per clear-counter step -- see header
    output wire         vram_clearing,
    output wire         clear_done,    // vclr_cnt[15] -- the clear pass finished
    output wire [15:0]  vclr_cnt_out,  // raw count -- pcehero_nano_top.v's vram_addr
                                        // during the clear, and the g13 GAO tap, both
                                        // need the full value, not just the done bit
    output wire         reset_n
);

reg [15:0] vclr_cnt = 16'd0;   // bit 15 set = done
assign vclr_cnt_out = vclr_cnt;

always @(posedge clk_sys) begin
    if (!sys_rst_n || loading) begin
        vclr_cnt <= 16'd0;               // rerun the clear after any reload
    end else if (!vclr_cnt[15] && !loading && clear_tick) begin
        vclr_cnt <= vclr_cnt + 1'b1;
    end
end

assign clear_done    = vclr_cnt[15];
assign vram_clearing = ~vclr_cnt[15] & ~loading;
assign reset_n        = sys_rst_n & ~loading & ~vram_clearing;

endmodule
