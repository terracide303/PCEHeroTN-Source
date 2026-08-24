//
// pce_slots.v - the four-phase memory cycle, aligned to the PC Engine's dots.
//
// memory_ctrl does not take a request; it takes a *phase*. It watches
// (video_dhclk, video_dlclk) and keys off two specific corners:
//
//     (1,1)  a CPU request may start here
//     (0,0)  the CPU request completes here
//
// and separately uses video_dlclk alone to decide, cycle by cycle, whether the
// SDRAM is serving the CPU port or the VDP port (`SdrSta[1] <= video_dlclk`).
//
// MSXHeroTN's vdp_ssg generates that pattern from a 4-state dot counter, and
// the sequence of (DH,DL) it emits is:
//
//     (0,1) -> (1,0) -> (0,0) -> (1,1) -> repeat
//
// This reproduces it exactly. Inventing a different pattern would be a way to
// discover, slowly, which corners the controller actually cares about.
//
// WHY IT IS ALIGNED TO VIDEO_CE
// -----------------------------
// The VDC drives RAM_A and RAM_RD *combinationally* from its current SLOT, and
// SLOT advances on the dot clock enable. So the address is valid for exactly
// one dot period, and the VRAM read has to happen inside it -- there is no
// ready signal and no way to stall the VDC.
//
// huc6260 generates that enable as clk_sys divided by 8, 6 or 4, for the
// 5.37, 7.16 and 10.74 MHz dot clocks. A four-phase cycle is clk_sys / 4. So
// at the fastest dot clock there is exactly one memory cycle per dot, and one
// and a half or two at the slower ones.
//
// Restarting the phase counter on each VIDEO_CE therefore puts the memory
// cycle inside the window where the address is valid, in every mode. Free
// running would give an arbitrary and drifting relationship instead.
//
// **This alignment is the assumption to check first if graphics come out
// nearly right.** Being one phase out does not fail loudly -- it fetches the
// neighbouring tile or sprite row now and then.
//
// UNTESTED. No Gowin build has been run.
//

module pce_slots (
    input  wire clk_sys,
    input  wire reset,

    // one pulse per PC Engine dot, from pce_top's VIDEO_CE
    input  wire video_ce,

    output reg  video_dhclk,
    output reg  video_dlclk
);

// The four-state counter, restarted by each dot so the memory cycle keeps a
// fixed relationship to the VDC's address.
reg [1:0] phase = 2'd0;

always @(posedge clk_sys) begin
    if (reset) begin
        phase       <= 2'd0;
        video_dhclk <= 1'b0;
        video_dlclk <= 1'b1;
    end else begin
        if (video_ce) phase <= 2'd0;
        else          phase <= phase + 2'd1;

        // Emitted one cycle behind the phase, exactly as vdp_ssg registers
        // its outputs. The pattern, not the encoding, is what matters.
        case (video_ce ? 2'd0 : (phase + 2'd1))
            2'd0: begin video_dhclk <= 1'b0; video_dlclk <= 1'b1; end
            2'd1: begin video_dhclk <= 1'b1; video_dlclk <= 1'b0; end
            2'd2: begin video_dhclk <= 1'b0; video_dlclk <= 1'b0; end
            2'd3: begin video_dhclk <= 1'b1; video_dlclk <= 1'b1; end
        endcase
    end
end

endmodule
