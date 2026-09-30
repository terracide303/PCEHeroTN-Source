// #32 / #153 -- CLOSES(sim): drives rtl/joypad.v's JOY_OUT[1:0] (CLR, SEL)
// the way a game's pad-read routine does and checks the low nibble it
// returns against the byte the real protocol predicts (rtl/joypad.v's own
// header has the working originals this was diffed against). The
// CPU-visible byte also carries a fixed upper nibble ("1011", no CD-ROM
// unit) that rtl/pce_top_extram.vhd already drives, not this module --
// folded into the expected byte here so each check reads as "the byte a
// real I/O-port read returns".
//
// #153 multitap sequence (MiSTer TurboGrafx16.sv input_block): write
// SEL=1,CLR=1 (tap -> port 0, reads 0000); SEL=1,CLR=0 (port 0 D-pad);
// SEL=0 (port 0 buttons); SEL=1 again -- a rising edge -- steps to port 1;
// and so on for 5 ports.
//
// #159 turbo (MiSTer Controller = 2 Turbo): with turbo off, III-VI do
// nothing and every #153 scan is unchanged; with it on, plain I/II still
// read pressed on every scan while held, III/IV (V/VI) make I/II alternate
// with a period of 8 (4) scans, P2's turbo reaches port 1 only.
//
// Build / run: sh sim/run_joypad.sh
`timescale 1ns/1ps

module tb_joypad;

    reg clk = 0;
    always #10 clk = ~clk;

    // {run, select, ii, i, left, down, right, up}, active-high
    reg [7:0] p1 = 0, p2 = 0;
    reg sel = 0, clr = 0;
    reg [3:0] t1 = 0, t2 = 0;   // {VI, V, IV, III}
    reg turbo = 0;

    wire [3:0] joy_in, joy_in_1pad;

    joypad #(.MULTITAP(1)) dut (
        .clk (clk), .joy_out_sel (sel), .joy_out_clr (clr),
        .p1 (p1), .p2 (p2), .p1_turbo (t1), .p2_turbo (t2),
        .turbo_en (turbo), .joy_in (joy_in)
    );

    // MULTITAP=0 -- the port must stay pinned at P1 whatever SEL does
    joypad #(.MULTITAP(0)) dut_1pad (
        .clk (clk), .joy_out_sel (sel), .joy_out_clr (clr),
        .p1 (p1), .p2 (p2), .p1_turbo (t1), .p2_turbo (t2),
        .turbo_en (turbo), .joy_in (joy_in_1pad)
    );

    localparam UP = 8'h01, RIGHT = 8'h02, DOWN = 8'h04, LEFT = 8'h08,
               I  = 8'h10, II    = 8'h20, SELECT = 8'h40, RUN = 8'h80;

    integer errors = 0;

    // write the O port, then give it a few clk_sys cycles as the CPU would
    // (a real read is several CPU cycles = tens of clk_sys after the write)
    task wr;
        input s, c;
        begin
            @(negedge clk); sel = s; clr = c;
            repeat (4) @(negedge clk);
        end
    endtask

    task check;
        input [255:0] name;
        input [3:0]   got;
        input [7:0]   expect_byte;
        reg [7:0] got_byte;
        begin
            got_byte = {4'b1011, got};
            if (got_byte !== expect_byte) begin
                errors = errors + 1;
                $display("  FAIL %0s: got %02h want %02h", name, got_byte, expect_byte);
            end else
                $display("  pass %0s: %02h", name, got_byte);
        end
    endtask

    // one full tap scan: CLR, then D-pad/buttons for each of 5 ports.
    // want[i] = {buttons nibble, dpad nibble} as the CPU should see it.
    task scan;
        input [255:0] name;
        input [7:0] w0, w1, w2, w3, w4;
        reg [7:0] want [0:4];
        integer i;
        begin
            want[0] = w0; want[1] = w1; want[2] = w2; want[3] = w3; want[4] = w4;
            $display(" scan: %0s", name);
            wr(1, 1); check("CLR high reads 0", joy_in, 8'hB0);
            wr(1, 0);
            for (i = 0; i < 5; i = i + 1) begin
                if (i != 0) wr(1, 0);   // SEL rising edge -> next port
                check("dpad   ", joy_in, {4'hB, want[i][3:0]});
                wr(0, 0);
                check("buttons", joy_in, {4'hB, want[i][7:4]});
            end
        end
    endtask

    // #159: one BIOS-order scan, keeping only the button nibbles of
    // ports 0 and 1 (active-low, as the CPU reads them)
    reg [3:0] b0, b1;
    task scan_buttons;
        begin
            wr(1, 1); wr(1, 0); wr(0, 0); b0 = joy_in;
            wr(1, 0); wr(0, 0); b1 = joy_in;
            wr(1, 0); wr(0, 0); wr(1, 0); wr(0, 0); wr(1, 0); wr(0, 0);
        end
    endtask

    // #159: 16 scans; bit k of pat0/pat1 = "port 0/1 button `bit` pressed"
    reg [15:0] pat0, pat1;
    task run16;
        input integer bit_;
        integer k;
        begin
            for (k = 0; k < 16; k = k + 1) begin
                scan_buttons;
                pat0[k] = ~b0[bit_];
                pat1[k] = ~b1[bit_];
            end
        end
    endtask

    task expect_pat;
        input [255:0] name;
        input [15:0] got;
        input integer half;   // 0 = must be steady pressed, -1 = steady released
        integer k, bad;
        begin
            bad = 0;
            for (k = 0; k < 16; k = k + 1) begin
                if (half == 0  && !got[k]) bad = 1;
                if (half == -1 &&  got[k]) bad = 1;
                if (half > 0 && k + half < 16 && got[k] == got[k + half]) bad = 1;
            end
            if (half > 0 && (got == 16'h0000 || got == 16'hFFFF)) bad = 1;
            if (bad) begin
                errors = errors + 1;
                $display("  FAIL %0s: pattern %016b", name, got);
            end else
                $display("  pass %0s: pattern %016b", name, got);
        end
    endtask

    initial begin
        repeat (3) @(negedge clk);

        // ---- nothing pressed: every port all-1 (active-low, released) ----
        scan("idle", 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF);

        // ---- P1 alone, one input at a time (the #32 single-pad checks) ----
        p1 = I;      scan("P1 I",      8'hEF, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = II;     scan("P1 II",     8'hDF, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = SELECT; scan("P1 Select", 8'hBF, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = RUN;    scan("P1 Run",    8'h7F, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = UP;     scan("P1 Up",     8'hFE, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = RIGHT;  scan("P1 Right",  8'hFD, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = DOWN;   scan("P1 Down",   8'hFB, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = LEFT;   scan("P1 Left",   8'hF7, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = 0;

        // ---- P2 alone: must appear on port 1 only ----
        p2 = LEFT | II;  scan("P2 Left+II", 8'hFF, 8'hD7, 8'hFF, 8'hFF, 8'hFF);
        p2 = RUN | UP;   scan("P2 Run+Up",  8'hFF, 8'h7E, 8'hFF, 8'hFF, 8'hFF);

        // ---- both at once, different inputs: independent ----
        p1 = RIGHT | I; p2 = DOWN | SELECT;
        scan("P1 Right+I, P2 Down+Select", 8'hED, 8'hBB, 8'hFF, 8'hFF, 8'hFF);

        // ---- MULTITAP=0: SEL edges never leave port 0 ----
        $display(" MULTITAP=0");
        wr(1, 1); check("CLR high reads 0", joy_in_1pad, 8'hB0);
        wr(1, 0); check("dpad    (P1)", joy_in_1pad, 8'hBD);
        wr(0, 0); check("buttons (P1)", joy_in_1pad, 8'hBE);
        wr(1, 0); check("dpad after edge (still P1)",    joy_in_1pad, 8'hBD);
        wr(0, 0); check("buttons after edge (still P1)", joy_in_1pad, 8'hBE);

        // ---- the scan wraps back to port 0 only through CLR ----
        $display(" CLR mid-scan returns to P1");
        wr(1, 1); wr(1, 0); wr(0, 0); wr(1, 0);          // now on port 1
        check("port 1 dpad", joy_in, 8'hBB);
        wr(1, 1); wr(1, 0);
        check("after CLR, port 0 dpad", joy_in, 8'hBD);

        // ---- #159 turbo ----
        p1 = 0; p2 = 0; t1 = 0; t2 = 0;
        $display(" #159 turbo off: III/IV/V/VI do nothing");
        turbo = 0; t1 = 4'b1111; t2 = 4'b1111;
        run16(0); expect_pat("off, P1 III+V -> I", pat0, -1);
                  expect_pat("off, P2 III+V -> I", pat1, -1);
        run16(1); expect_pat("off, P1 IV+VI -> II", pat0, -1);
        t1 = 0; t2 = 0;
        p1 = RIGHT | I; p2 = DOWN | SELECT;
        scan("off, P1 Right+I, P2 Down+Select", 8'hED, 8'hBB, 8'hFF, 8'hFF, 8'hFF);
        p1 = 0; p2 = 0;

        $display(" #159 turbo on");
        turbo = 1;
        scan("on, idle", 8'hFF, 8'hFF, 8'hFF, 8'hFF, 8'hFF);
        p1 = I;   run16(0); expect_pat("on, P1 I held: every scan", pat0, 0);
                            expect_pat("on, P1 I: P2 untouched",            pat1, -1);
        p1 = II;  run16(1); expect_pat("on, P1 II held: every scan", pat0, 0);
        p1 = 0;
        t1 = 4'b0001; run16(0); expect_pat("on, P1 III -> I every 4 scans", pat0, 4);
                                expect_pat("on, P1 III: P2 untouched",      pat1, -1);
        t1 = 4'b0010; run16(1); expect_pat("on, P1 IV -> II every 4 scans", pat0, 4);
        t1 = 4'b0100; run16(0); expect_pat("on, P1 V -> I every 2 scans",   pat0, 2);
        t1 = 4'b1000; run16(1); expect_pat("on, P1 VI -> II every 2 scans", pat0, 2);
        t1 = 4'b0001; p1 = I;
                      run16(0); expect_pat("on, P1 III + plain I: I held",  pat0, 0);
        t1 = 0; p1 = 0;
        t2 = 4'b0001; run16(0); expect_pat("on, P2 III -> I every 4 scans", pat1, 4);
                                expect_pat("on, P2 III: P1 untouched",      pat0, -1);
        t2 = 4'b1000; run16(1); expect_pat("on, P2 VI -> II every 2 scans", pat1, 2);
        t2 = 0;
        p1 = RIGHT | I; p2 = DOWN | SELECT;
        scan("on, P1 Right+I, P2 Down+Select", 8'hED, 8'hBB, 8'hFF, 8'hFF, 8'hFF);
        p1 = 0; p2 = 0; turbo = 0;

        $display("============================================================");
        $display(" tb_joypad   RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_joypad failed");
        $finish;
    end

endmodule
