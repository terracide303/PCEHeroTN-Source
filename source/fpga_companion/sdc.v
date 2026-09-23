/*
    sdc.v

    SDC (SPI target 3) interface to the IO MCU -- core-initiated direction.

    Decodes SPI_SDC_INSERTED (cmd 4) and SPI_SDC_DIRECT (cmd 6), the two
    commands the MCU sends once a file is chosen in the OSD browser and
    turns out to be contiguous on the SD card: INSERTED carries the file's
    byte size, DIRECT carries the starting *physical* sector. Once both have
    arrived, the core can read the file sequentially from that start sector
    using its own SD card connection (rtl/rom_sdc_loader.v + the vendored
    wondertang/sd_reader.sv), with no further MCU involvement.

    SPI_SDC_CORE_RW (cmd 2, per-sector core-to-MCU request/response) is
    deliberately NOT decoded here -- it exists for non-contiguous images and
    this board has its own physical SD pins, so the contiguous/DIRECT path
    is the only one a ROM loader needs. See docs/PLAN.md #30 for the
    upstream sources this was checked against (FPGA-Companion SPI.md and
    src/sdc.c, MiSTle-Dev, both fetched and read directly, not assumed).

    Byte layout on the wire (from src/sdc.c's sdc_image_inserted() /
    sdc_image_enable_direct(), MSB first), framed the same
    data_in_strobe/data_in_start/data_in way mcu_spi_new.v already frames
    hid.v and sysctrl.v's targets -- data_in_start marks the command byte,
    then one byte per data_in_strobe pulse after that:
      byte 0: drive number
      byte 1..4: 32-bit value, MSB first (file size for INSERTED,
                 start sector for DIRECT)
*/

module sdc (
    input        clk,
    input        reset,

    input        data_in_strobe,
    input        data_in_start,
    input  [7:0] data_in,

    // one clk-wide pulse the cycle the 5th byte (value[7:0]) lands; the
    // drive/value registers are stable from that same cycle onward, held
    // until the next INSERTED/DIRECT command
    output reg        inserted_strobe,
    output reg [7:0]  inserted_drive,
    output reg [31:0] inserted_size,

    output reg        direct_strobe,
    output reg [7:0]  direct_drive,
    output reg [31:0] direct_start_sector
);

localparam [7:0] CMD_INSERTED = 8'd4;
localparam [7:0] CMD_DIRECT   = 8'd6;

reg [7:0] command;
reg [2:0] state;

always @(posedge clk) begin
    inserted_strobe <= 1'b0;
    direct_strobe   <= 1'b0;

    if (reset) begin
        state   <= 3'd0;
        command <= 8'd0;
    end else if (data_in_strobe) begin
        if (data_in_start) begin
            state   <= 3'd0;
            command <= data_in;
        end else begin
            if (state != 3'd7) state <= state + 3'd1;

            if (command == CMD_INSERTED) begin
                case (state)
                    3'd0: inserted_drive        <= data_in;
                    3'd1: inserted_size[31:24]   <= data_in;
                    3'd2: inserted_size[23:16]   <= data_in;
                    3'd3: inserted_size[15:8]    <= data_in;
                    3'd4: begin
                        inserted_size[7:0] <= data_in;
                        inserted_strobe    <= 1'b1;
                    end
                    default: ;
                endcase
            end

            if (command == CMD_DIRECT) begin
                case (state)
                    3'd0: direct_drive               <= data_in;
                    3'd1: direct_start_sector[31:24]  <= data_in;
                    3'd2: direct_start_sector[23:16]  <= data_in;
                    3'd3: direct_start_sector[15:8]   <= data_in;
                    3'd4: begin
                        direct_start_sector[7:0] <= data_in;
                        direct_strobe            <= 1'b1;
                    end
                    default: ;
                endcase
            end
        end
    end
end

endmodule
