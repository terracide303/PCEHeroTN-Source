//
// sim-only trivial stand-ins for the two stock hdl-util/hdmi packet modules,
// for rung 3 of #34 (sim/tb_pce_scandoubler.v).  iverilog cannot elaborate the
// real packet_picker.sv (multi-dimensional unpacked-array ports -- a known tool
// limit; the real modules still synthesise under Gowin).  The rung-3 bench is
// about pce_hdmi_di's DATA-ISLAND TIMING -- window placement, mode values,
// guard/preamble ordering, per-line packet cadence, clk_audio rate -- none of
// which needs the real ECC / packet contents.  These stubs are port-compatible
// with the real modules so the same pce_hdmi_di drives them unchanged.
//
// NOT in build_nano.tcl.  The Gowin build uses the real source/hdmi/*.sv.
//
`timescale 1ns/1ps

module packet_picker #(
    parameter integer VIDEO_ID_CODE = 4,
    parameter real    VIDEO_RATE = 0,
    parameter         IT_CONTENT = 1'b0,
    parameter integer AUDIO_BIT_WIDTH = 16,
    parameter integer AUDIO_RATE = 0,
    parameter [8*8-1:0]  VENDOR_NAME = 0,
    parameter [8*16-1:0] PRODUCT_DESCRIPTION = 0,
    parameter [7:0]      SOURCE_DEVICE_INFORMATION = 0
) (
    input  wire        clk_pixel,
    input  wire        clk_audio,
    input  wire        reset,
    input  wire        video_field_end,
    input  wire        packet_enable,
    input  wire [4:0]  packet_pixel_counter,
    input  wire [AUDIO_BIT_WIDTH-1:0] audio_sample_word [1:0],
    input  wire        aspect_16_9,
    output wire [23:0] header,
    output wire [55:0] sub [3:0]
);
    // packet hand-outs -- the bench reads this hierarchically for cadence
    integer packets_started = 0;
    always @(posedge clk_pixel) if (!reset && packet_enable) packets_started = packets_started + 1;

    assign header  = {16'd0, 8'h02};
    assign sub[0]  = {51'd0, packet_pixel_counter};
    assign sub[1]  = 56'd0;
    assign sub[2]  = 56'd0;
    assign sub[3]  = 56'd0;
endmodule


module packet_assembler (
    input  wire        clk_pixel,
    input  wire        reset,
    input  wire        data_island_period,
    input  wire [23:0] header,
    input  wire [55:0] sub [3:0],
    output wire [8:0]  packet_data,
    output reg  [4:0]  counter = 5'd0
);
    always @(posedge clk_pixel)
        if (reset)                   counter <= 5'd0;
        else if (data_island_period) counter <= counter + 5'd1;

    assign packet_data = {counter, header[3:0]};
endmodule
