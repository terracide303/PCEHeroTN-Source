//
// flash_reader.v - stream bytes out of the Tang's boot flash.
//
// The HuCard is 256 KB, far too big for block RAM, so it lives in SDRAM. But
// nothing can preload SDRAM at configuration time, and the SD card path is
// phase 1.4's *later* half. So the ROM goes in the Tang's own flash --
// written once with `openFPGALoader --external-flash` -- and is copied into
// SDRAM at start-up.
//
// That is exactly what MSXHeroTN does with its BIOS pack at 0x200000, so the
// approach is proven on this board rather than invented here.
//
// This is a plain sequential reader: one 0x03 READ command, then bytes stream
// out for as long as CS stays low. CoreSwitch's flash_bulk.v erases, programs
// and verifies, which is a different job -- but its SPI engine is the same
// shape and its hard-won lessons apply:
//
//   * CS needs a real gap between commands. One cycle is 37 ns at 27 MHz
//     against a 30-50 ns minimum, so eight cycles are used here.
//   * The bit to send after a shift is shreg[7], not shreg[6]. Getting that
//     wrong sends every byte with a bit missing, and cost a build cycle.
//
// Sequential read has no per-byte overhead: address once, then a byte every
// eight clocks. At 43.2 MHz with two clocks per bit that is ~2.7 MB/s, so
// 256 KB arrives in under a tenth of a second -- faster than flash_bulk's
// 180 KB/s, which was dominated by page-program time rather than reading.
//
// UNTESTED. No Gowin build has been run.
//

module flash_reader (
    input  wire        clk,
    input  wire        rstn,

    // SPI to the boot flash
    output reg         sclk,
    output reg         cs_n,
    output reg         mosi,
    input  wire        miso,

    // Hold start high until busy rises.
    input  wire        start,

    // **BACK-PRESSURE, restored 2026-09-04 (#75) -- see rom_loader.v.**
    //
    // Both original cores flow-control the ROM download: source/mist/sdram.v
    // and source/mister/ddram.sv use a we_req/we_ack toggle, and the producer
    // waits for the acknowledge before sending the next word.
    //
    // This reader had none. It pulsed dout_valid for ONE cycle and immediately
    // started the next SPI transfer, so any byte arriving while rom_loader was
    // busy writing was **silently lost** -- leaving stale or missing bytes
    // scattered through the image, identically on every boot because the
    // timing repeats. That is exactly what the block checksums have been
    // reporting.
    //
    // Raise `hold` while you cannot accept a byte. The reader finishes the
    // transfer in flight, presents it, and then waits.
    input  wire        hold,
    input  wire [23:0] base_addr,
    input  wire [23:0] length,

    // One pulse per byte, with the byte and its index.
    output reg  [7:0]  dout,
    output reg         dout_valid,
    output reg  [23:0] dout_index,

    output reg         busy,
    output reg         done
);

localparam CMD_READ = 8'h03;

// ---------------------------------------------------------------------------
// byte-level SPI, mode 0: MOSI changes on the falling edge, MISO is sampled
// on the rising one. Two clocks per bit.
reg        xfer_req;
reg [7:0]  xfer_tx;
reg [7:0]  xfer_rx;
reg        xfer_ack;
reg [3:0]  bitcnt;
reg [7:0]  shreg;
reg        phase;
reg        xfer_active;

always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        sclk <= 1'b0; mosi <= 1'b0; xfer_active <= 1'b0; xfer_ack <= 1'b0;
        bitcnt <= 4'd0; shreg <= 8'd0; phase <= 1'b0; xfer_rx <= 8'd0;
    end else begin
        xfer_ack <= 1'b0;
        if (!xfer_active) begin
            sclk <= 1'b0;
            if (xfer_req) begin
                shreg <= xfer_tx; bitcnt <= 4'd8; phase <= 1'b0;
                xfer_active <= 1'b1; mosi <= xfer_tx[7];
            end
        end else if (!phase) begin
            sclk  <= 1'b1;
            shreg <= { shreg[6:0], miso };
            phase <= 1'b1;
        end else begin
            sclk   <= 1'b0;
            phase  <= 1'b0;
            bitcnt <= bitcnt - 4'd1;
            if (bitcnt == 4'd1) begin
                xfer_active <= 1'b0;
                xfer_rx     <= shreg;
                xfer_ack    <= 1'b1;
            end else
                // shreg was shifted left on the rising edge, so the next bit
                // out is bit 7 -- not bit 6. flash_bulk.v learned this.
                mosi <= shreg[7];
        end
    end
end

// ---------------------------------------------------------------------------
localparam S_IDLE  = 3'd0;
localparam S_GAP   = 3'd1;
localparam S_CMD   = 3'd2;
localparam S_ADDR  = 3'd3;
localparam S_DATA  = 3'd4;
localparam S_DONE  = 3'd5;
localparam S_HOLD  = 3'd6;   // byte delivered, let `hold` settle
localparam S_HOLD2 = 3'd7;   // now sample it

reg [2:0]  state;
reg [1:0]  sub;
reg [23:0] cur;
reg [23:0] remaining;
reg [7:0]  gap;

// The index OF THE BYTE BEING PRESENTED, which is not the same as a counter
// incremented alongside it. dout_valid and dout_index are both registered, so
// incrementing a single counter in the cycle dout_valid rises would label byte
// N with index N+1 -- and the whole ROM would land in SDRAM shifted by one.
reg [23:0] idx;

wire [7:0] addr_byte = (sub == 2'd0) ? cur[23:16] :
                       (sub == 2'd1) ? cur[15:8]  : cur[7:0];

always @(posedge clk or negedge rstn) begin
    if (!rstn) begin
        state <= S_IDLE; cs_n <= 1'b1; xfer_req <= 1'b0;
        busy <= 1'b0; done <= 1'b0; dout_valid <= 1'b0;
        cur <= 24'd0; remaining <= 24'd0; sub <= 2'd0; gap <= 8'd0; idx <= 24'd0;
        dout <= 8'd0; dout_index <= 24'd0;
    end else begin
        xfer_req   <= 1'b0;
        dout_valid <= 1'b0;

        case (state)

        S_IDLE: begin
            cs_n <= 1'b1;
            if (start) begin
                busy       <= 1'b1;
                cur        <= base_addr;
                remaining  <= length;
                idx        <= 24'd0;
                dout_index <= 24'd0;
                gap        <= 8'd0;
                state      <= S_GAP;
            end
        end

        // A guaranteed CS-high gap before the command. flash_bulk.v needed
        // this: one cycle is 37 ns against a 30-50 ns minimum.
        S_GAP: begin
            cs_n <= 1'b1;
            if (gap == 8'd8) begin
                gap      <= 8'd0;
                cs_n     <= 1'b0;
                xfer_tx  <= CMD_READ;
                xfer_req <= 1'b1;
                sub      <= 2'd0;
                state    <= S_CMD;
            end else
                gap <= gap + 8'd1;
        end

        S_CMD: if (xfer_ack) begin
            xfer_tx  <= addr_byte;
            xfer_req <= 1'b1;
            sub      <= sub + 2'd1;
            state    <= S_ADDR;
        end

        S_ADDR: if (xfer_ack) begin
            if (sub == 2'd3) begin
                // Address sent. CS stays low and bytes now stream out for as
                // long as we keep clocking -- no per-byte command.
                xfer_tx  <= 8'h00;
                xfer_req <= 1'b1;
                state    <= S_DATA;
            end else begin
                xfer_tx  <= addr_byte;
                xfer_req <= 1'b1;
                sub      <= sub + 2'd1;
            end
        end

        S_DATA: if (xfer_ack) begin
            dout       <= xfer_rx;
            dout_valid <= 1'b1;
            dout_index <= idx;          // the index of THIS byte
            idx        <= idx + 24'd1;

            if (remaining <= 24'd1) begin
                cs_n  <= 1'b1;
                busy  <= 1'b0;
                done  <= 1'b1;
                state <= S_DONE;
            end else begin
                remaining <= remaining - 24'd1;
                state     <= S_HOLD;
            end
        end

        // **ONE SETTLE CYCLE, THEN SAMPLE. The delay is the whole fix.**
        //
        // `hold` is driven from rom_loader's `state != S_COPY`, and on the cycle
        // a byte is delivered the loader is STILL in S_COPY -- it moves to
        // S_WRITE on the next clock. Sampling `hold` immediately therefore sees
        // it low, launches the next transfer, and that byte lands while the
        // loader is away writing. It is dropped.
        //
        // Measured in simulation before this fix: one wrong byte every 106,
        // with the SDRAM write count still exactly correct -- because a missed
        // EVEN byte leaves hold_lo stale and the word is written anyway, with a
        // wrong low half. 65 bad bytes in 8 KB, invisible to six LEDs.
        //
        // Same shape as S_DUMMYW in rom_loader, and for the same reason.
        S_HOLD: state <= S_HOLD2;

        S_HOLD2: if (!hold) begin
            xfer_tx  <= 8'h00;
            xfer_req <= 1'b1;
            state    <= S_DATA;
        end

        S_DONE: cs_n <= 1'b1;

        default: state <= S_IDLE;

        endcase
    end
end

endmodule
