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

module sdram_model #(parameter POISON = 32'hDEADBEEF,
    // #wideline (2026-09-22): was implicitly 1 always -- this model never
    // drove more than one word per CMD_READ regardless of what the real
    // chip's mode register said, because nothing here ever needed more
    // than that before. pce_sdram_bank2.v now programs BURST_LENGTH="001"
    // (2) for ROM reads; BURST_LEN here must match whatever the RTL under
    // test actually configures, or this model silently tests a narrower
    // burst than the real chip would deliver. Sequential burst only
    // (matches our own ACCESS_TYPE=0 setting) -- wraps within a
    // BURST_LEN-word-aligned boundary, which is what JEDEC sequential
    // bursts do and is also the only case this project's controller ever
    // issues (always BURST_LEN-aligned starting addresses).
    parameter integer BURST_LEN = 1,
    // #227: CAS latency 2 or 3 -- 3 adds one more output stage (p2/d2).
    parameter integer CAS_LAT = 2
) (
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
    reg [31:0] p0, p1, p2; reg d0, d1, d2 = 1'b0;
    // #227: read DQM is enforced too. DQM sampled at edge n masks the beat
    // the chip presents at edge n+2 (read DQM latency 2, any CL); a masked
    // lane is high-Z, so a controller that unmasks the wrong cycles reads z.
    reg [3:0] dqm_d = 4'hF;
    reg [3:0] ln1 = 4'h0, ln2 = 4'h0;
    wire [3:0] ln = (CAS_LAT == 3) ? ({4{d2}} & ln2) : ({4{d1}} & ln1);
    wire [31:0] pq = (CAS_LAT == 3) ? p2 : p1;
    assign dq = {ln[3] ? pq[31:24] : 8'bz, ln[2] ? pq[23:16] : 8'bz,
                 ln[1] ? pq[15: 8] : 8'bz, ln[0] ? pq[ 7: 0] : 8'bz};

    integer n_wr = 0, n_rd = 0;

    // #wideline: burst continuation state. beat 0 of a READ is still driven
    // directly from the CMD_READ branch below (unchanged); this only drives
    // beats 1..BURST_LEN-1, one per subsequent cycle, address auto-
    // incrementing -- plain increment, not JEDEC's full wrap-within-boundary
    // rule, because this controller only ever issues BURST_LEN-aligned start
    // addresses (a plain increment IS the correct wrap for an aligned start).
    reg [2:0]  burst_left;
    reg [22:0] burst_addr;
    initial begin burst_left = 3'd0; burst_addr = 23'd0; end

    always @(posedge clk) begin
        p2 <= p1; d2 <= d1;   // #227 CL3 stage
        dqm_d <= dqm;
        ln1 <= ~dqm_d;        // CL2: the beat driven after this edge
        ln2 <= ~dqm_d;        // CL3: same rule, one stage later
        p1 <= p0; d1 <= d0; p0 <= 32'bx; d0 <= 1'b0;

        if (burst_left != 3'd0) begin
            p0 <= mem[burst_addr];
            d0 <= 1'b1;
            burst_addr <= burst_addr + 23'd1;
            burst_left <= burst_left - 3'd1;
        end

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
                // #wideline: arm beats 1..BURST_LEN-1 (beat 0 is the
                // assignment right above, same as always).
                if (BURST_LEN > 1) begin
                    burst_addr <= a + 23'd1;
                    burst_left <= BURST_LEN[2:0] - 3'd1;
                end
            end
            default: ;
        endcase
    end
endmodule
