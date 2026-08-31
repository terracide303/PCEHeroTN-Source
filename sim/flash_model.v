// SPI flash, mode 0, command 0x03 + 24-bit address then streaming data.
//
// MOSI is sampled on the RISING edge, MISO changes on the FALLING edge.
// It answers as fast as it is clocked -- like the real part -- so a consumer
// with no back-pressure drops bytes here exactly as it does on hardware.
`timescale 1ns/1ps

module flash_model #(
    parameter IMG  = "sim/game.hex",
    parameter BASE = 24'h400000,
    parameter SIZE = 262144
)(
    input wire sclk, input wire cs_n, input wire mosi, output wire miso
);
    reg [7:0] img [0:SIZE-1];
    initial $readmemh(IMG, img);

    reg [7:0]  shin  = 0, shout = 0;
    reg [2:0]  bitc  = 0;
    reg [7:0]  bytec = 0;
    reg [23:0] a     = 0;

    assign miso = shout[7];

    always @(negedge cs_n) begin
        bitc <= 0; bytec <= 0; shout <= 0;
    end

    // sample the master
    always @(posedge sclk) if (!cs_n) begin
        shin <= {shin[6:0], mosi};
        bitc <= bitc + 3'd1;
        if (bitc == 3'd7) begin
            bytec <= bytec + 8'd1;
            case (bytec)
                8'd1: a[23:16] <= {shin[6:0], mosi};
                8'd2: a[15: 8] <= {shin[6:0], mosi};
                8'd3: a[ 7: 0] <= {shin[6:0], mosi};
                default: ;
            endcase
        end
    end

    // drive the slave line: load a fresh byte at the start of each data byte,
    // shift otherwise
    always @(negedge sclk) if (!cs_n) begin
        if (bitc == 3'd0 && bytec >= 8'd4) begin
            shout <= img[(a - BASE) % SIZE];
            a     <= a + 24'd1;
        end else begin
            shout <= {shout[6:0], 1'b0};
        end
    end
endmodule
