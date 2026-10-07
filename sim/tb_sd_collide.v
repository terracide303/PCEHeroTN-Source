// #207: line-buffer READ/WRITE COLLISIONS in pce_scandoubler, at REAL geometry.
//
// UG285 (1.3.7E) 3.3 Semi Dual Port Mode, note [1]: "Performing read and write
// operations to the same address at the same time is not allowed." prim_sim.v
// does not model that, so tb_pce_scandoubler.v cannot see it. This bench counts
// it: every clk_pixel read edge whose word address equals a word the clk_sys
// side wrote, in the same block, within WIN ns either side.
//
//   NEW=1 (default): the #133 CRT-Lite doubler -- 2x SDPX9B, write 9 / read 18,
//                    4-lane ring. A write to lane L dot d hits 18-bit word d of
//                    block L[1]; every read hits word rd_dot of BOTH blocks.
//   NEW=0          : the cae4529 doubler (fed7ab0) -- one inferred RAM,
//                    address {bank, dot} on both sides.
//
// Real geometry: source line 2730 clk_sys, active (HBL low) 2160 clk_sys from
// h=456, VIDEO_CE every 8/6/4 clk_sys; clk_pixel = clk_sys * 2/3; module
// defaults (OLINE 910, content window 95..814, V_CONTENT_START 40).
// Run: sh sim/run_sd_collide.sh
`timescale 1ns/1ps

module tb_sd_collide;
    parameter integer NEW   = 1;
    parameter integer CRT   = 0;
    parameter integer DCC   = 0;          // 0 / 1 / 2 -> 5.37 / 7.16 / 10.74 MHz
    parameter integer WIN   = 24;         // ns: "the same time" (one clk_sys period)
    parameter integer LINES = 80;         // source lines simulated
    parameter integer SETTLE = 3;         // lines before counting: the first line
                                          // start has not phased the reader yet

    localparam integer LINE = 2730, HACT0 = 456, HACTW = 2160;

    reg clk_sys = 0;   always #12 clk_sys   = ~clk_sys;     // 24 ns
    reg clk_pixel = 0; initial #5 forever #18 clk_pixel = ~clk_pixel;  // 36 ns

    integer h = 0, v = 0;
    reg ce = 0, vs = 0, hbl = 1;
    reg [2:0] r = 0, g = 0, b = 0;
    wire [1:0] dcc = DCC[1:0];
    integer div;
    initial div = (DCC == 0) ? 8 : (DCC == 1) ? 6 : 4;

    always @(posedge clk_sys) begin
        if (h == LINE-1) begin h <= 0; v <= v + 1; end else h <= h + 1;
        ce  <= (h % div == 0);
        hbl <= !((h >= HACT0) && (h < HACT0 + HACTW));
        vs  <= (v == 1);                  // one frame start, so oy runs from 0
        {r, g, b} <= {v[2:0], h[5:3], 3'b101};
    end

    wire [23:0] rgb; wire de, hsync, vsync;
    pce_scandoubler dut (
        .clk_sys(clk_sys), .ce(ce), .r(r), .g(g), .b(b), .hs(1'b0), .vs(vs),
        .hbl(hbl), .vbl(1'b0), .dcc(dcc),
        .clk_pixel(clk_pixel), .rgb(rgb), .de(de), .hsync(hsync), .vsync(vsync)
`ifdef SD_NEW
        , .crt_en(CRT[0])
`endif
    );

    // ---- write log: last write time per (block, word) --------------------
    realtime wt [0:2047];                 // index {block, word[9:0]}
    integer i;
    initial for (i = 0; i < 2048; i = i + 1) wt[i] = -1.0e9;

    integer wa;
    always @(posedge clk_sys) begin
`ifdef SD_NEW
        if (dut.lb_we) begin
            wa = {dut.wr_lane[1], 1'b0, dut.wr_dot9};
            wt[wa] = $realtime;
        end
`else
        if (!(dut.hbl_d && !hbl) && ce && !hbl && dut.wr_dot < 512) begin
            wa = {dut.wr_sel, 1'b0, dut.wr_dot[8:0]};
            wt[wa] = $realtime;
        end
`endif
    end

    // ---- reads: every clk_pixel edge; compare against writes either side ----
    // A write AFTER the read (within WIN) is caught by keeping the read log too.
    realtime rt [0:2047];
    initial for (i = 0; i < 2048; i = i + 1) rt[i] = -1.0e9;

    integer n_rd = 0, n_col = 0, n_col_cont = 0, n_col_used = 0;
    integer ra, blk;
    reg in_c, used;
    always @(posedge clk_pixel) begin
        in_c = (dut.ox >= 95) && (dut.ox <= 815);
`ifdef SD_NEW
        for (blk = 0; blk < 2; blk = blk + 1) begin
            ra = {blk[0], 1'b0, dut.rd_dot9};
            rt[ra] = $realtime;
            n_rd = n_rd + 1;
            if (v >= SETTLE && $realtime - wt[ra] < WIN) begin
                // used: a lane the output takes this line lives in this block
                used = in_c && ((dut.line_own[1] == blk[0]) ||
                       (dut.line_crt && ((dut.line_prv[1] == blk[0]) || (dut.line_nxt[1] == blk[0]))));
                n_col = n_col + 1;
                if (in_c) n_col_cont = n_col_cont + 1;
                if (used) n_col_used = n_col_used + 1;
            end
        end
`else
        ra = {dut.rd_bank, 1'b0, dut.rd_dot};
        rt[ra] = $realtime;
        n_rd = n_rd + 1;
        if (v >= SETTLE && $realtime - wt[ra] < WIN) begin
            n_col = n_col + 1;
            if (in_c) begin n_col_cont = n_col_cont + 1; n_col_used = n_col_used + 1; end
        end
`endif
    end

    // write-after-read within WIN (same word): the other half of "same time"
    integer n_war = 0;
    always @(posedge clk_sys) begin
`ifdef SD_NEW
        if (v >= SETTLE && dut.lb_we && ($realtime - rt[{dut.wr_lane[1], 1'b0, dut.wr_dot9}] < WIN)) begin
            n_war = n_war + 1;
            if (n_war <= 3) $display("  write-after-read: line %0d h %0d dot %0d ox %0d", v, h, dut.wr_dot9, dut.ox);
        end
`else
        if (v >= SETTLE && !(dut.hbl_d && !hbl) && ce && !hbl && dut.wr_dot < 512 &&
            ($realtime - rt[{dut.wr_sel, 1'b0, dut.wr_dot[8:0]}] < WIN))
            n_war = n_war + 1;
`endif
    end

    initial begin
        #(LINES * LINE * 24.0);
        $display("collide NEW=%0d CRT=%0d DCC=%0d WIN=%0dns lines %0d..%0d: reads=%0d  read-after-write=%0d (in content %0d, on a lane shown %0d)  write-after-read=%0d  -> %s",
                 NEW, CRT, DCC, WIN, SETTLE, LINES-1, n_rd, n_col, n_col_cont, n_col_used, n_war,
                 (n_col + n_war == 0) ? "PASS" : "FAIL");
        $finish;
    end
endmodule
