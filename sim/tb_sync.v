// **The sync SOURCE for the chipset VRAM port** (#86, rung 3).
//
// #85's tb_vram.v proved the chipset path is coherent *when the controller's
// dot edge and the VDC's dot edge are the same signal* -- it drove both from
// one DOT_CLKRAM counter. That is not what the shipped design does: the
// controller's `video_dhclk`/`video_dlclk` come from the FREE-RUNNING `frp_*`
// generator in pcehero_nano_top.v (a clk_sys / 2 four-phase counter -> a fixed
// 16-clk_ram = 5.37 MHz dot), while the VDC fetches VRAM on `VIDEO_CE`, which
// tracks the GAME's dot clock (12 clk_ram = 7.16 MHz for R-Type II). #86 has to
// pick the sync source; this bench is the evidence.
//
// Same DUT + model as tb_vram.v. What changes: the VDC dot cadence and the
// controller's dot edge are now SEPARATE generators, chosen by SYNC_SRC, and
// the VDC's dot clock can be STALLED mid-frame (a VIDEO_CE stall -- what the VDC
// does every end-of-line, and for a long stretch while it is held in
// core_reset during the boot VRAM clear).
//
//   SYNC_SRC = 0  controller edge == VDC edge          (== tb_vram.v / #85; parity check)
//   SYNC_SRC = 1  controller edge = fixed FRP_CLKRAM    (the SHIPPED frp_* free-running gen)
//   SYNC_SRC = 2  controller edge = VIDEO_CE, no failsafe (dies on a stall)
//   SYNC_SRC = 3  controller edge = VIDEO_CE + failsafe  (THE PICK: slaved to the VDC,
//                                                         free-runs at FAILSAFE_CLKRAM
//                                                         only while VIDEO_CE is quiet)
//
// STALL_AT > 0 freezes the VDC dot clock from that dot for STALL_DOTS dot
// periods -- VIDEO_CE gone, VDC address/we frozen combinationally, exactly the
// stall the "sync-death" comment in pcehero_nano_top.v is about.
//
// MEASURES (same names as tb_vram.v where they carry over):
//   bad_rd / bad_final   VDC read or read-back != the zero-latency shadow
//   n_drop / serve ratio  VDC slots the controller could not start on time
//   syncs_in_stall        dut.sync pulses seen WHILE the VDC clock is frozen
//                         -- 0 == the controller went dead with the VDC (the
//                         sync-death mechanism); > 0 == the source stayed alive
//
// Build (one point):
//   iverilog -g2012 -I rtl -o sim/sync.vvp \
//     -Ptb_sync.VDC_CLKRAM=12 -Ptb_sync.SYNC_SRC=3 -Ptb_sync.SYNC_DELAY=3 \
//     -Ptb_sync.STALL_AT=8000 -Ptb_sync.STALL_DOTS=400 \
//     sim/tb_sync.v rtl/pce_sdram_ctrl.v source/nanomig/sdram.sv sim/sdram_model.v
//   vvp sim/sync.vvp
// Sweep: sh sim/run_sync.sh
`timescale 1ns/1ps

module tb_sync;

    // ---- overridable via -P ----------------------------------------------
    parameter integer VDC_CLKRAM = 12;   // VDC dot clock: 16 / 12 / 8
    parameter integer SYNC_SRC   = 3;    // 0 / 1 / 2 / 3  (see header)
    parameter integer SYNC_DELAY = 3;    // forwarded into pce_sdram_ctrl
    parameter integer FRP_CLKRAM = 16;   // SYNC_SRC=1: the shipped frp_* dot,
                                         // clk_sys(43.2)/2 phase, /8 dot = 16 clk_ram
    parameter integer FAILSAFE_CLKRAM = 20; // SYNC_SRC=3: free-run only after the
                                         // VDC has been quiet this long. > the
                                         // 16-clk_ram slowest legit dot, so a
                                         // slow-but-live dot clock is never fought;
                                         // ~1.25x it, so refresh (which counts
                                         // sync pulses) stays healthy in a stall.
    parameter integer NDOTS      = 24000;
    parameter integer WR_EVERY   = 8;
    parameter integer NWRITES    = 2000;
    parameter integer WARMUP     = 128;
    parameter integer STALL_AT   = 0;    // dot index to start a VIDEO_CE stall (0 = none)
    parameter integer STALL_DOTS = 0;    // length of the stall, in VDC dot periods

    // ---- clocks: 43.2 / 86.4 MHz, 2:1 (clocks.v) ------------------------
    reg clk_sys = 0, clk_ram = 0, rstn = 0;
    always #11.574 clk_sys = ~clk_sys;
    always #5.787  clk_ram = ~clk_ram;

    // =====================================================================
    // VDC DOT CADENCE -- the real dot clock, stallable.
    // =====================================================================
    reg        vdc_frozen = 0;
    reg  [1:0] vdc_ph = 0;              // 0..VDC_CLKRAM-1 folded to a 2-region wave
    integer    vdc_c = 0;
    reg        vdc_dh = 0, vdc_dl = 1;  // (dh,dl) = (0,1) at region 0
    always @(posedge clk_ram) begin
        if (!vdc_frozen) begin
            vdc_c <= vdc_c + 1;
            if      (vdc_c % VDC_CLKRAM == 0)              begin vdc_dl <= 1; vdc_dh <= 0; end
            else if (vdc_c % VDC_CLKRAM == VDC_CLKRAM/2)   begin vdc_dl <= 0; vdc_dh <= 1; end
        end
        // frozen: vdc_c and vdc_dh/vdc_dl hold -- VIDEO_CE gone, address frozen
    end

    // VDC dot boundary, in clk_ram
    reg vdc_dl_d1 = 0;
    always @(posedge clk_ram) vdc_dl_d1 <= vdc_dl;
    wire vdc_dot = vdc_dl & ~vdc_dl_d1 & ~vdc_frozen;

    // =====================================================================
    // CONTROLLER DOT EDGE -- what feeds pce_sdram_ctrl.video_d{h,l}clk.
    // Produce a "start a controller dot now" pulse per SYNC_SRC, then shape
    // it into the (dh,dl) wave the controller recovers its edge from.
    // =====================================================================
    integer frp_c = 0;
    wire frp_dot = (frp_c % FRP_CLKRAM == 0);
    always @(posedge clk_ram) frp_c <= frp_c + 1;

    integer fs_since = 0;                       // clk_ram since the last controller dot
    wire fs_timeout = (fs_since >= FAILSAFE_CLKRAM);

    wire ctl_new_dot = (SYNC_SRC == 0) ? vdc_dot            :  // == #85
                       (SYNC_SRC == 1) ? frp_dot            :  // shipped frp_*
                       (SYNC_SRC == 2) ? vdc_dot            :  // VIDEO_CE, no failsafe
                                         (vdc_dot | fs_timeout); // VIDEO_CE + failsafe

    always @(posedge clk_ram)
        if (ctl_new_dot) fs_since <= 0;
        else             fs_since <= fs_since + 1;

    // shape: hold region-0 (dh,dl)=(0,1) for CTL_HOLD clk_ram after each
    // ctl_new_dot, region-2 (1,0) otherwise. `dl & ~dh` then rises exactly
    // once per ctl_new_dot -- which is all pce_sdram_ctrl's `sync` keys on.
    localparam integer CTL_HOLD = 3;            // < the shortest dot gap (8)
    integer shp = 999;
    always @(posedge clk_ram) begin
        if (ctl_new_dot) shp <= 0;
        else if (shp < 100) shp <= shp + 1;
    end
    wire ctl_dl = (shp < CTL_HOLD);
    wire ctl_dh = ~ctl_dl;

    // ---- unreset-register seed (sim/README_VERILOG.md) ------------------
    initial begin
        dut.ram.ack    = 1'b0;
        dut.ram.p2_ack = 1'b0;
    end

    // =====================================================================
    // THE VDC MODEL -- identical in spirit to tb_vram.v: combinational for one
    // dot, a read fetch every dot, one CPU-path write every WR_EVERY dots,
    // every fetch of an already-written word so the return is checkable.
    // Advances on the VDC's own dot boundary (frozen with the clock).
    // =====================================================================
    reg  [14:0] vdc_addr = 0;
    reg  [15:0] vdc_din  = 0;
    reg         vdc_we   = 0, vdc_rd = 0;

    reg  [15:0] shadow    [0:32767];
    reg         written   [0:32767];
    reg         committed [0:32767];

    integer wr_ptr = 0, rd_ptr = 0, dots_done = 0;
    reg     frame_active = 0, verify_active = 0;
    integer verify_ptr = 0;

    // VDC-side coherence: what huc6270 actually does -- present RAM_A for a dot,
    // latch RAM_DI on a later DCK_CE. If the controller did not service that dot
    // in time, `vram_dout` still holds an earlier dot's word => the VDC latches
    // the wrong tile/CG byte. Checked GRACE dots after the fetch, at the VDC's
    // own cadence, so a dot the sync source skipped entirely is still scored.
    parameter integer GRACE = 2;   // dot periods the memory has to return a
                                   // fetch before the VDC latches it. huc6270
                                   // wants ~1 (latch on the next DCK_CE); 2 is
                                   // the generous reading. Overridable via -P.
    integer vdc_rd_dots = 0;      // read dots issued in the measured frame
    integer vdc_checked = 0;      // of those, checkable (committed) and scored
    integer vdc_bad     = 0;      // ... and the controller had the wrong word ready
    reg  [14:0] rd_hist_addr [0:7];
    reg         rd_hist_vld  [0:7];
    integer h;
    initial for (h = 0; h < 8; h = h + 1) begin rd_hist_addr[h]=0; rd_hist_vld[h]=0; end
    integer dph = 0;             // rolling index into rd_hist_*

    reg vdc_dl_d2 = 0;
    always @(posedge clk_sys) vdc_dl_d2 <= vdc_dl;
    wire new_dot = vdc_dl & ~vdc_dl_d2 & ~vdc_frozen;   // dot boundary on clk_sys

    integer i_init;
    initial for (i_init = 0; i_init < 32768; i_init = i_init + 1) begin
        written[i_init]   = 1'b0;
        committed[i_init] = 1'b0;
    end

    function [14:0] wr_addr_of;  input integer k; wr_addr_of = (k * 37) % 32768; endfunction
    function [15:0] wr_data_of;  input integer k; wr_data_of = (k * 37) ^ 16'hC3A5; endfunction

    always @(posedge clk_sys) begin
        if (!rstn) begin
            vdc_we <= 0; vdc_rd <= 0; vdc_addr <= 0; vdc_din <= 0;
        end else if (new_dot && frame_active) begin
            dots_done <= dots_done + 1;

            // score the fetch from GRACE dots ago against what the controller
            // has ready on vram_dout NOW (the VDC's latch point)
            if (rd_hist_vld[(dph + 8 - GRACE) % 8]) begin : SCORE
                reg [14:0] a; a = rd_hist_addr[(dph + 8 - GRACE) % 8];
                if (committed[a]) begin
                    vdc_checked <= vdc_checked + 1;
                    if (vram_dout !== shadow[a]) begin
                        vdc_bad <= vdc_bad + 1;
                        if (vdc_bad < 12)
                            $display("  VDC STALE vaddr %05h  dout %04h  want %04h  (dot %0d)",
                                     a, vram_dout, shadow[a], dots_done);
                    end
                end
            end
            rd_hist_vld[dph]  <= 1'b0;    // default: this dot is not a scorable read

            // write-slot phase RAMPS (+1 every 64 dots) so writes are not
            // pinned to a fixed clk_ram grid -- otherwise WR_EVERY*VDC_CLKRAM
            // (96 at 7.16 MHz) is an exact multiple of FRP_CLKRAM (16) and the
            // frp source's write drops hide behind a lucky phase lock.
            if ((dots_done >= WARMUP)
                && (((dots_done + dots_done/64) % WR_EVERY) == 3)
                && (wr_ptr < NWRITES)) begin
                vdc_we   <= 1'b1;
                vdc_rd   <= 1'b0;
                vdc_addr <= wr_addr_of(wr_ptr);
                vdc_din  <= wr_data_of(wr_ptr);
                shadow [wr_addr_of(wr_ptr)] <= wr_data_of(wr_ptr);
                written[wr_addr_of(wr_ptr)] <= 1'b1;
                wr_ptr <= wr_ptr + 1;
            end else begin
                vdc_we   <= 1'b0;
                vdc_rd   <= 1'b1;
                if (wr_ptr > 0) begin
                    vdc_addr <= wr_addr_of(rd_ptr % wr_ptr);
                    rd_ptr <= rd_ptr + 1;
                    if (dots_done >= WARMUP) begin
                        vdc_rd_dots <= vdc_rd_dots + 1;
                        rd_hist_addr[dph] <= wr_addr_of(rd_ptr % wr_ptr);
                        rd_hist_vld[dph]  <= 1'b1;
                    end
                end else
                    vdc_addr <= 15'd0;
            end
            dph <= (dph + 1) % 8;
        end else if (new_dot && verify_active) begin
            vdc_we <= 1'b0;
            vdc_rd <= 1'b1;
            vdc_addr <= verify_ptr[14:0];
        end
        // frozen: vdc_* hold their last value (combinational address frozen)
    end

    // ---- top's registered copies of the VDC outputs --------------------
    reg [14:0] vram_addr_r; reg [15:0] vram_din_r; reg vram_we_r, vram_rd_r;
    always @(posedge clk_sys) begin
        vram_addr_r <= vdc_addr;
        vram_din_r  <= vdc_din;
        vram_we_r   <= vdc_we;
        vram_rd_r   <= vdc_rd;
    end

    // ---- DUT ----------------------------------------------------------
    wire [15:0] vram_dout;
    wire        mem_ready;

    wire sdram_clk, sdram_cke, sdram_cs_n, sdram_cas_n, sdram_ras_n, sdram_wen_n;
    wire [10:0] sdram_addr; wire [1:0] sdram_ba; wire [3:0] sdram_dqm;
    wire [31:0] sdram_dq;

    pce_sdram_ctrl #(.SYNC_DELAY(SYNC_DELAY)) dut (
        .clk_27m (clk_sys), .clk_108m (clk_ram), .clk_sdram (clk_ram),
        .bus_reset_n (rstn),
        .ram_din16 (16'd0), .ram_wword (1'b0),
        .video_dhclk (ctl_dh), .video_dlclk (ctl_dl),

        .ram_din (8'd0), .ram_req (1'b0), .ram_write (1'b0), .ram_addr (23'd0),
        .ram_dout (), .ram_dout_w (), .ram_busy (),

        .vram_din (vram_din_r), .vram_write (vram_we_r), .vram_rd (vram_rd_r),
        .vram_addr ({2'b00, vram_addr_r}), .vram_dout (vram_dout),

        .bus_rfsh_n (1'b1), .mem_ready (mem_ready),
        .cstate_out (), .dbg_sync (), .dbg_sdst (), .dbg_p2ack (),

        .O_sdram_clk (sdram_clk), .O_sdram_cke (sdram_cke),
        .O_sdram_cs_n (sdram_cs_n), .O_sdram_cas_n (sdram_cas_n),
        .O_sdram_ras_n (sdram_ras_n), .O_sdram_wen_n (sdram_wen_n),
        .O_sdram_addr (sdram_addr), .O_sdram_ba (sdram_ba),
        .O_sdram_dqm (sdram_dqm), .IO_sdram_dq (sdram_dq)
    );

    sdram_model mem (
        .clk (clk_ram), .dq (sdram_dq), .addr (sdram_addr), .dqm (sdram_dqm),
        .ba (sdram_ba), .cs_n (sdram_cs_n), .ras_n (sdram_ras_n),
        .cas_n (sdram_cas_n), .we_n (sdram_wen_n)
    );

    // ---- snoop the chipset access (as tb_vram.v) ----------------------
    integer n_acc = 0, n_drop = 0, n_req_dots = 0;
    integer bad_rd = 0, bad_final = 0, checked_rd = 0;
    integer syncs_in_stall = 0, syncs_total = 0;

    reg        rd_pending = 0, wr_pending = 0;
    reg [14:0] rd_pending_addr = 0, wr_pending_addr = 0;

    wire req_now   = (vram_rd_r | vram_we_r);
    wire measuring = (frame_active && dots_done >= WARMUP);

    always @(posedge clk_ram) begin
        if (rstn && dut.sync) begin
            syncs_total <= syncs_total + 1;
            if (vdc_frozen) syncs_in_stall <= syncs_in_stall + 1;
        end
        if (rstn && dut.sync && measuring) begin
            if (req_now) begin
                n_req_dots <= n_req_dots + 1;
                if (dut.ch_cs && !dut.yield_next)      n_drop <= n_drop + 1;
                else if (!dut.ch_cs) begin
                    n_acc <= n_acc + 1;
                    if (vram_we_r) begin wr_pending <= 1'b1; wr_pending_addr <= vram_addr_r; end
                    else           begin rd_pending <= 1'b1; rd_pending_addr <= vram_addr_r; end
                end
            end
        end
        if (rstn && dut.ch_done) begin
            if (wr_pending) begin
                wr_pending <= 1'b0;
                committed[wr_pending_addr] <= 1'b1;
            end
            if (rd_pending) begin
                rd_pending <= 1'b0;
                if (committed[rd_pending_addr]) begin
                    checked_rd <= checked_rd + 1;
                    if (dut.ch_dout !== shadow[rd_pending_addr]) begin
                        bad_rd <= bad_rd + 1;
                        if (bad_rd < 12)
                            $display("  BAD READ  vaddr %05h  got %04h  want %04h",
                                     rd_pending_addr, dut.ch_dout, shadow[rd_pending_addr]);
                    end
                end
            end
        end
    end

    // ---- sequence ---------------------------------------------------
    integer t;
    initial begin
        rstn = 0;
        repeat (40) @(posedge clk_ram);
        rstn = 1;

        t = 0;
        while (!mem_ready && t < 200000) begin @(posedge clk_ram); t = t + 1; end
        if (!mem_ready) begin $display("FAIL  sdram never became ready"); $finish; end

        repeat (4*VDC_CLKRAM) @(posedge clk_ram);
        frame_active = 1;
        @(negedge new_dot);
        while (dots_done < NDOTS) @(posedge clk_sys);
        frame_active = 0;

        repeat (8*VDC_CLKRAM) @(posedge clk_ram);

        verify_active = 1;
        for (verify_ptr = 0; verify_ptr < 32768; verify_ptr = verify_ptr + 1) begin
            if (written[verify_ptr[14:0]]) begin
                @(posedge new_dot);
                repeat (3*VDC_CLKRAM) @(posedge clk_ram);
                if (vram_dout !== shadow[verify_ptr[14:0]]) begin
                    bad_final = bad_final + 1;
                    if (bad_final < 12)
                        $display("  BAD FINAL vaddr %05h  got %04h  want %04h",
                                 verify_ptr[14:0], vram_dout, shadow[verify_ptr[14:0]]);
                end
            end
        end
        verify_active = 0;

        $display("============================================================");
        $display(" tb_sync  VDC_CLKRAM=%0d  SYNC_SRC=%0d  SYNC_DELAY=%0d",
                 VDC_CLKRAM, SYNC_SRC, SYNC_DELAY);
        $display("          STALL_AT=%0d  STALL_DOTS=%0d  FAILSAFE_CLKRAM=%0d",
                 STALL_AT, STALL_DOTS, FAILSAFE_CLKRAM);
        $display("   writes issued   : %0d", wr_ptr);
        $display("   read checks     : %0d", checked_rd);
        $display("   chipset accesses: %0d", n_acc);
        $display("   request-dots    : %0d", n_req_dots);
        $display("   dropped slots   : %0d", n_drop);
        if (n_req_dots > 0)
            $display("   serve ratio     : %0d.%02d",
                     (100*n_acc)/n_req_dots / 100, (100*n_acc)/n_req_dots % 100);
        $display("   syncs total     : %0d", syncs_total);
        $display("   syncs in stall  : %0d", syncs_in_stall);
        $display("   VDC read dots   : %0d", vdc_rd_dots);
        if (vdc_rd_dots > 0)
            $display("   access coverage : %0d.%02d   (chipset accesses / VDC read dots -- <1.00 = VDC fetches got no slot)",
                     (100*n_acc)/vdc_rd_dots / 100, (100*n_acc)/vdc_rd_dots % 100);
        $display("   bad_rd          : %0d   (serviced VDC read returned the wrong word)", bad_rd);
        $display("   bad_final       : %0d   (a written word did not read back)", bad_final);
        $display("   VDC stale (info): %0d   (wrong word on vram_dout %0d dots after the fetch -- phase-sensitive)",
                 vdc_bad, GRACE);
        $display("   RESULT          : %s",
                 (bad_rd == 0 && bad_final == 0
                  && (100*n_acc)/vdc_rd_dots >= 99) ? "PASS -- VRAM coherent"
                                                    : "FAIL -- VRAM incoherent");
        $display("============================================================");
        $finish;
    end

    // ---- the VIDEO_CE stall ---------------------------------------------
    // Freeze the VDC dot clock from dot STALL_AT for STALL_DOTS dot periods.
    initial begin
        if (STALL_AT > 0) begin
            @(posedge rstn);
            wait (dots_done >= STALL_AT);
            vdc_frozen = 1'b1;
            // drop the read-history that straddles the freeze -- those fetches'
            // GRACE window never elapses (the VDC clock is stopped), so scoring
            // them on thaw against a mid-flight access is a boundary artifact,
            // not an incoherence. Post-thaw fetches are scored normally.
            for (h = 0; h < 8; h = h + 1) rd_hist_vld[h] = 1'b0;
            $display("  [%0t] VIDEO_CE STALL start  (dot %0d)", $time, dots_done);
            repeat (STALL_DOTS * VDC_CLKRAM) @(posedge clk_ram);
            vdc_frozen = 1'b0;
            $display("  [%0t] VIDEO_CE STALL end    (%0d dot periods, syncs seen in stall: %0d)",
                     $time, STALL_DOTS, syncs_in_stall);
        end
    end

    // global watchdog
    initial begin
        #500_000_000;
        $display("FAIL  watchdog: sim did not finish (possible freeze)");
        $display("   dots_done=%0d n_acc=%0d n_drop=%0d syncs_total=%0d",
                 dots_done, n_acc, n_drop, syncs_total);
        $finish;
    end

endmodule
