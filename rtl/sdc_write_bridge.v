//
// sdc_write_bridge.v
//
// #31 round 22: converts rom_sdc_loader.v's own "held want, pulsed ack"
// write-catcher contract into the plain req/busy contract
// pce_sdram_bank2_client.v (and every other client of it) already speaks.
// This is NOT an arbiter -- it drives exactly one client's own dedicated
// path, the same job rom_loader.v's S_SDCWRITE/S_SDCWRITE2 states did
// before round 22 (removed from rom_loader.v this round; the two states
// below are a straight extraction of that same, already-proven sequence
// into its own module, not a redesign). What changed is WHERE this sits:
// no longer inside rom_loader.v's own arbitrated ram_addr/ram_req bus --
// see pce_sdram_bank2.v's own sdcw_* port and 3-way request-latch comment
// for why that mattered (round 21's regression, docs/RESUME_HERE.md).
//
`default_nettype none

module sdc_write_bridge (
    input  wire        clk,      // clk_sys -- same domain as rom_sdc_loader.v
    input  wire        rstn,

    // rom_sdc_loader.v's own write-catcher request -- held until acked.
    input  wire        sdc_want_write,
    input  wire [22:0] sdc_write_addr,
    input  wire [7:0]  sdc_write_din,
    output reg         sdc_write_ack,

    // pce_sdram_bank2_client.v's byte-addressed CPU-port-shaped contract.
    output reg  [22:0] ram_addr,
    output reg  [7:0]  ram_din,
    output reg         ram_req,
    input  wire        ram_busy
);

localparam S_IDLE  = 2'd0,
           S_WRITE  = 2'd1,   // ram_req asserted, waiting for ram_busy
           S_WRDONE = 2'd2;   // ram_req dropped, waiting for !ram_busy

reg [1:0] state;

always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state         <= S_IDLE;
        ram_addr      <= 23'd0;
        ram_din       <= 8'd0;
        ram_req       <= 1'b0;
        sdc_write_ack <= 1'b0;
    end else begin
        sdc_write_ack <= 1'b0;

        case (state)
            S_IDLE: if (sdc_want_write) begin
                ram_addr <= sdc_write_addr;
                ram_din  <= sdc_write_din;
                ram_req  <= 1'b1;
                state    <= S_WRITE;
            end

            S_WRITE: if (ram_busy) state <= S_WRDONE;

            S_WRDONE: begin
                ram_req <= 1'b0;
                if (!ram_busy) begin
                    sdc_write_ack <= 1'b1;
                    state         <= S_IDLE;
                end
            end

            default: state <= S_IDLE;
        endcase
    end
end

endmodule
`default_nettype wire
