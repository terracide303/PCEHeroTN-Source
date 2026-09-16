// Behavioural 32-bit SDR SDRAM that ENFORCES DQM.
//
// Fidelity is not the point. The point is that a masked write which touches a
// lane it was told to leave alone, or fails to touch one it was told to write,
// leaves evidence. PCEHeroTN lost a week to a ROM load whose bytes did not
// arrive, with six LEDs as the only instrument.
//
// Unwritten memory reads as POISON, never zero: zero is a plausible ROM byte
// and hides a missing write.
//
// #112 (2026-09-16) -- ALSO ENFORCES THE ACTIVATE-WHILE-OPEN PROTOCOL RULE.
// Added after this exact class of bug went undetected through three GAO
// rounds and two clean simulation runs: pce_sdram_bank2.v built its
// READ/WRITE auto-precharge flag at address bit 8 instead of bit 10 (the
// real pin, per source/nanomig/sdram.sv's own proven construction --
// `sd_addr_cas[10] <= 1'b1;`), so auto-precharge never actually fired. This
// model previously had no concept of "already open" at all -- CMD_ACTIVE
// unconditionally updated row[ba] regardless of prior state, so a missing
// precharge was invisible: the model doesn't need a bank closed to accept a
// new ACTIVATE, but real silicon does (JEDEC: re-ACTIVATE to an open bank
// without an intervening PRECHARGE is illegal and its result on real
// hardware is not the RTL's problem to define -- it's a protocol violation
// to catch, not a case to model correctly). `activate_while_open_violations`
// below counts exactly that: any CMD_ACTIVE where `bank_open[ba]` is already
// set. A future engine that still doesn't precharge/close its banks between
// accesses will now fail sim instead of passing clean and only failing on
// hardware.
`timescale 1ns/1ps

module sdram_model #(parameter POISON = 32'hDEADBEEF) (
    input  wire        clk,
    inout  wire [31:0] dq,
    input  wire [10:0] addr,
    input  wire [3:0]  dqm,
    input  wire [1:0]  ba,
    input  wire        cs_n, ras_n, cas_n, we_n
);
    localparam CMD_ACTIVE = 3'b011, CMD_READ = 3'b101, CMD_WRITE = 3'b100,
               CMD_PRECHARGE = 3'b010;
    localparam AP_BIT = 10;   // the real auto-precharge pin -- source/nanomig/sdram.sv

    reg [31:0] mem [0:(4*2048*256)-1];
    reg [10:0] row [0:3];
    integer i;
    reg bank_open [0:3];
    integer activate_while_open_violations = 0;
    initial begin
        for (i = 0; i < 4*2048*256; i = i + 1) mem[i] = POISON;
        for (i = 0; i < 4; i = i + 1) begin row[i] = 0; bank_open[i] = 1'b0; end
    end

    wire [2:0] cmd = {ras_n, cas_n, we_n};

    // CAS 2
    reg [31:0] p0, p1; reg d0, d1;
    assign dq = d1 ? p1 : 32'bz;

    integer n_wr = 0, n_rd = 0;

    always @(posedge clk) begin
        p1 <= p0; d1 <= d0; p0 <= 32'bx; d0 <= 1'b0;
        if (!cs_n) case (cmd)
            CMD_ACTIVE: begin
                if (bank_open[ba]) begin
                    activate_while_open_violations = activate_while_open_violations + 1;
                    $display("PROTOCOL VIOLATION: CMD_ACTIVE to bank %0d while already open (no PRECHARGE/auto-precharge in between) at time %0t", ba, $time);
                end
                row[ba] <= addr;
                bank_open[ba] <= 1'b1;
            end
            CMD_PRECHARGE: for (i = 0; i < 4; i = i + 1) bank_open[i] <= 1'b0;
            CMD_WRITE: begin : W
                reg [22:0] a; a = {ba, row[ba], addr[7:0]};
                if (!dqm[0]) mem[a][ 7: 0] <= dq[ 7: 0];
                if (!dqm[1]) mem[a][15: 8] <= dq[15: 8];
                if (!dqm[2]) mem[a][23:16] <= dq[23:16];
                if (!dqm[3]) mem[a][31:24] <= dq[31:24];
                n_wr = n_wr + 1;
                if (addr[AP_BIT]) bank_open[ba] <= 1'b0;
            end
            CMD_READ: begin : R
                reg [22:0] a; a = {ba, row[ba], addr[7:0]};
                p0 <= mem[a]; d0 <= 1'b1; n_rd = n_rd + 1;
                if (addr[AP_BIT]) bank_open[ba] <= 1'b0;
            end
            default: ;
        endcase
    end
endmodule
