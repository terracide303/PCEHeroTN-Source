// #32 -- CLOSES(sim): drives rtl/joypad.v's JOY_OUT[0] (SEL) and a few
// buttons, checks the low nibble it returns against the byte the real
// protocol predicts (rtl/joypad.v's own header has the two working
// originals this was diffed against). The CPU-visible byte also carries a
// fixed upper nibble ("1011", no CD-ROM unit) that rtl/pce_top_extram.vhd
// already drives, not this module -- folded into EXPECT_BYTE here only so
// the check reads as "the byte a real I/O-port read returns", matching the
// ticket's own CLOSES text, while still only exercising the nibble this
// module owns.
//
// Build / run: sh sim/run_joypad.sh
`timescale 1ns/1ps

module tb_joypad;

    reg pad_up = 0, pad_down = 0, pad_left = 0, pad_right = 0;
    reg pad_i = 0, pad_ii = 0, pad_select = 0, pad_run = 0;
    reg sel = 0;

    wire [3:0] joy_in;

    joypad dut (
        .joy_out_sel (sel),
        .pad_up      (pad_up),
        .pad_down    (pad_down),
        .pad_left    (pad_left),
        .pad_right   (pad_right),
        .pad_i       (pad_i),
        .pad_ii      (pad_ii),
        .pad_select  (pad_select),
        .pad_run     (pad_run),
        .joy_in      (joy_in)
    );

    integer errors = 0;

    task check;
        input [159:0] name;   // up to 20 chars -- longer names truncate silently
        input [7:0]   expect_byte;
        reg [7:0] got_byte;
        begin
            #1;
            got_byte = {4'b1011, joy_in};   // upper nibble as pce_top_extram.vhd drives it, CD_EN=0
            if (got_byte !== expect_byte) begin
                errors = errors + 1;
                $display("  FAIL %0s: got %02h want %02h", name, got_byte, expect_byte);
            end else
                $display("  pass %0s: %02h", name, got_byte);
        end
    endtask

    initial begin
        // ---- nothing pressed: both nibbles all-1 (active-low, released) ----
        sel = 0; check("idle, buttons", 8'hBF);
        sel = 1; check("idle, dpad",    8'hBF);

        // ---- one button at a time, SEL=0 (Run/Select/II/I) ----
        sel = 0;
        pad_i = 1;      check("I pressed",      8'hBE); pad_i = 0;
        pad_ii = 1;     check("II pressed",     8'hBD); pad_ii = 0;
        pad_select = 1; check("Select pressed", 8'hBB); pad_select = 0;
        pad_run = 1;    check("Run pressed",    8'hB7); pad_run = 0;

        // ---- one direction at a time, SEL=1 (Left/Right/Down/Up) ----
        sel = 1;
        pad_up = 1;     check("Up pressed",    8'hBE); pad_up = 0;
        pad_down = 1;   check("Down pressed",  8'hBD); pad_down = 0;
        pad_right = 1;  check("Right pressed", 8'hBB); pad_right = 0;
        pad_left = 1;   check("Left pressed",  8'hB7); pad_left = 0;

        // ---- a button held on the OTHER nibble must not leak through ----
        sel = 0;
        pad_up = 1;      // a D-pad press while SEL selects the buttons
        check("Up, SEL=buttons", 8'hBF);
        sel = 1;
        check("Up, SEL=dpad", 8'hBE);
        pad_up = 0;

        // ---- two at once, SEL=0: I + Run together ----
        sel = 0;
        pad_i = 1; pad_run = 1;
        check("I+Run pressed", 8'hB6);
        pad_i = 0; pad_run = 0;

        $display("============================================================");
        $display(" tb_joypad   RESULT: %s (%0d error%0s)",
                  (errors == 0) ? "PASS" : "FAIL", errors, (errors == 1) ? "" : "s");
        $display("============================================================");
        if (errors != 0) $fatal(1, "tb_joypad failed");
        $finish;
    end

endmodule
