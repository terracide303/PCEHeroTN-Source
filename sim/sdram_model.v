// Behavioural 32-bit SDR SDRAM that ENFORCES DQM.
//
// Fidelity is not the point. The point is that a masked write which touches a
// lane it was told to leave alone, or fails to touch one it was told to write,
// leaves evidence. PCEHeroTN lost a week to a ROM load whose bytes did not
// arrive, with six LEDs as the only instrument.
//
// Unwritten memory reads as POISON, never zero: zero is a plausible ROM byte
// and hides a missing write.
`timescale 1ns/1ps

module sdram_model #(parameter POISON = 32'hDEADBEEF) (
    input  wire        clk,
    inout  wire [31:0] dq,
    input  wire [10:0] addr,
    input  wire [3:0]  dqm,
    input  wire [1:0]  ba,
    input  wire        cs_n, ras_n, cas_n, we_n
);
    localparam CMD_ACTIVE = 3'b011, CMD_READ = 3'b101, CMD_WRITE = 3'b100;

    reg [31:0] mem [0:(4*2048*256)-1];
    reg [10:0] row [0:3];
    integer i;
    initial begin
        for (i = 0; i < 4*2048*256; i = i + 1) mem[i] = POISON;
        for (i = 0; i < 4; i = i + 1) row[i] = 0;
    end

    wire [2:0] cmd = {ras_n, cas_n, we_n};

    // CAS 2
    reg [31:0] p0, p1; reg d0, d1;
    assign dq = d1 ? p1 : 32'bz;

    integer n_wr = 0, n_rd = 0;

    always @(posedge clk) begin
        p1 <= p0; d1 <= d0; p0 <= 32'bx; d0 <= 1'b0;
        if (!cs_n) case (cmd)
            CMD_ACTIVE: row[ba] <= addr;
            CMD_WRITE: begin : W
                reg [22:0] a; a = {ba, row[ba], addr[7:0]};
                if (!dqm[0]) mem[a][ 7: 0] <= dq[ 7: 0];
                if (!dqm[1]) mem[a][15: 8] <= dq[15: 8];
                if (!dqm[2]) mem[a][23:16] <= dq[23:16];
                if (!dqm[3]) mem[a][31:24] <= dq[31:24];
                n_wr = n_wr + 1;
            end
            CMD_READ: begin : R
                reg [22:0] a; a = {ba, row[ba], addr[7:0]};
                p0 <= mem[a]; d0 <= 1'b1; n_rd = n_rd + 1;
            end
            default: ;
        endcase
    end
endmodule
