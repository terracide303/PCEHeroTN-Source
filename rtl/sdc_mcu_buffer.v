//
// sdc_mcu_buffer.v -- #31: a real dual-clock, true dual-port 512-byte RAM,
// the bridge between the companion SPI decode (clk_pixel, matches
// fpga_companion_inst) and the physical SD read engine (clk_sys, matches
// wondertang/sd_reader.sv). One sector's worth of bytes, one port per
// clock domain, each independently clocked -- the standard, low-risk way
// to move a whole block of data between two unrelated clocks without
// synchronising every individual byte write by hand (a plain register
// read/write is fine, and safe here, because the two sides never touch
// the buffer at the same time in practice: the MCU side only reads once
// side.b's own state machine has signalled the sector is ready, the exact
// same "won't collide because of how the FSMs are sequenced" property
// NanoMig's own sd_card.v relies on for its own single shared buffer).
//
// Ported from NanoMig's src/misc/sd_card.v (`sector_dpram`, read directly,
// not assumed -- Dennis's own suggestion to check that project for this).
//
module sdc_mcu_buffer (
    input        clk_a,      // clk_pixel -- companion/MCU side
    input  [8:0] addr_a,
    input  [7:0] din_a,
    input        we_a,
    output reg [7:0] dout_a,

    input        clk_b,      // clk_sys -- SD physical-engine side
    input  [8:0] addr_b,
    input  [7:0] din_b,
    input        we_b,
    output reg [7:0] dout_b
);

reg [7:0] mem [0:511];

always @(posedge clk_a) begin
    if (we_a) mem[addr_a] <= din_a;
    dout_a <= mem[addr_a];
end

always @(posedge clk_b) begin
    if (we_b) mem[addr_b] <= din_b;
    dout_b <= mem[addr_b];
end

endmodule
