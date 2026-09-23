# sim/vendor -- simulation-only third-party code

Not part of any build (`build_nano.tcl` etc. never `add_file` anything
here) -- these files exist only to give `sim/` testbenches something real
to test against, never shipped in a bitstream.

## sdModel.v

A behavioural SD card model (native SD bus protocol: `sdClk`/`cmd`/`dat[3:0]`,
no chip-select) -- responds to CMD0/8/55/41/2/3/9/7/16/17/24 the same way a
real card would, backed by a `$readmemh`-loaded byte array standing in for
the card's storage.

Origin: OpenCores "SD Card IP core" project (`sdcard_mass_storage_controller`),
author Adam Edvardsson, 2009, LGPL v2.1 (license text is the file's own
header block). Pulled via `mczerski/SD-card-controller`
(`bench/verilog/sdModel.v` on GitHub), which reuses it unmodified as that
project's own testbench SD card -- fetched 2026-09-23 for `#30`, since
neither NanoMig nor MiSTeryNano (checked first, the "same framework"
projects) ship an SD card behavioural model of their own: both rely on a
real card + the real companion MCU, never faking one in sim.

Chosen because it speaks the same native SD bus protocol
`source/fpga_companion/wondertang/sd_reader.sv` (`#30`'s own real,
working-on-hardware SD reader) expects, and its `OCR` response (CCS bit
clear) makes it present as a non-HC card -- consistent with
`sd_reader.sv`'s own `card_type` detection and its byte-address (not
block-number) argument convention for CMD17/24, checked against the
model's own `BlockAddr = inCmd[39:8]` byte-address handling before trusting
the pairing.

**Not unmodified any more.** Getting `sd_reader.sv` to actually complete a
read against this model (`sim/tb_rom_sdc_loader.v`, now PASS) surfaced four
real, distinct problems, three of them in this file -- each found by
running, not by inspection, and each documented at its own site in the
file:

1. **Icarus syntax**: an anonymous `sd_crc_7` instantiation, a bare
   (undirected) `tri`/`tri[3:0]` port pair -- both tolerated by whatever
   tool this was authored against, both hard syntax errors to Icarus.
   Behaviour-preserving.
2. **OCR busy-bit polarity, a real bug**: `OCR[31]<=~Busy;` is backwards
   against real ACMD41 semantics (bit 31 = 1 means power-up complete) --
   `sd_reader.sv`'s own real, hardware-proven ACMD41 polling looped forever
   against the original code, confirmed by tracing sdcmd_stat oscillating
   CMD55_41<->ACMD41 for 2M+ clk edges. Fixed: `OCR[31]<=Busy;`.
3. **CMD10 (SEND_CID, addressed) entirely unimplemented** -- confirmed
   absent (grepped the file), not a usage error: `sd_reader.sv`'s own real
   init sequence sends CMD9 then CMD10 and got no response at all for the
   latter. Added, mirroring the existing CMD9 case almost exactly (R2-type,
   136 bits, `CID` instead of `CSD` -- the same register CMD2's broadcast
   ALL_SEND_CID already uses).
4. **No real 1-bit SD-bus data transfer, ever** -- `BusWidth` is written by
   CMD6 but never read anywhere else in the file (grepped, confirmed): the
   model always sends a 4-bit nibble per `sdClk` edge regardless of
   negotiated width. `sd_reader.sv` only ever reads `dat[0]`. Sampling 1 of
   4 parallel bits from a monotonically-incrementing byte stream produces
   exactly the repeating-short-period garbage this testbench first hit.
   Added a real, additive `BusWidth==1` branch inside `WRITE_DATA` (the
   original 4-bit path is untouched, still used for `BusWidth==4`): a plain
   MSB-first serial send of the real 512-byte sector on `dat[0]` alone,
   correctness judged directly against `sd_reader.sv`'s own real
   RDURING/RTAIL expectations (read, not assumed -- including that the CRC
   value need not be correct, since `sd_reader.sv`'s own RTAIL state
   explicitly ignores it). Needed real timing margin before the start bit
   (`WD1_START`) -- too short and it fires while the host is still
   receiving CMD17's own R1 response and isn't polling for it yet, silently
   desyncing every bit after by however many were missed. Confirmed
   empirically (300, comfortably over the observed real ~140-edge
   overhead), not guessed from nothing.

Everything else in the file is unmodified from the fetched copy.
