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
    reg [1:0]  bytec = 0;    // command + 3 address bytes, then latched
    reg        in_data = 0;  // **not `bytec >= 4`**: see below
    reg [23:0] a     = 0;

    // `bytec` was [7:0] and compared with `>= 4`. It wrapped at 256, dropped
    // back below 4, and re-entered the address-capture phase -- so the model
    // restarted the stream every 256 bytes and served the image on a loop.
    // The symptom was byte 0x100 reading back as `62 c2 80 01`, the first four
    // bytes of the ROM, which looks exactly like an address-aliasing fault in
    // the DESIGN. A latching flag cannot do that.

    assign miso = shout[7];

    always @(negedge cs_n) begin
        bitc <= 0; bytec <= 0; shout <= 0; in_data <= 1'b0;
    end

    // sample the master
    always @(posedge sclk) if (!cs_n) begin
        shin <= {shin[6:0], mosi};
        bitc <= bitc + 3'd1;
        if (bitc == 3'd7 && !in_data) begin
            case (bytec)
                2'd1: a[23:16] <= {shin[6:0], mosi};
                2'd2: a[15: 8] <= {shin[6:0], mosi};
                2'd3: begin a[7:0] <= {shin[6:0], mosi}; in_data <= 1'b1; end
                default: ;
            endcase
            bytec <= bytec + 2'd1;
        end
    end

    // drive the slave line: load a fresh byte at the start of each data byte,
    // shift otherwise
    always @(negedge sclk) if (!cs_n) begin
        if (bitc == 3'd0 && in_data) begin
            shout <= img[(a - BASE) % SIZE];
            a     <= a + 24'd1;
        end else begin
            shout <= {shout[6:0], 1'b0};
        end
    end
endmodule
