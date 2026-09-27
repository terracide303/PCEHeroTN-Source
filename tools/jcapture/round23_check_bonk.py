#!/usr/bin/env python3
"""
#31 round 23 -- cross-check jcapture2 round23_bonkdq.tcl's own CSV output
against Bonk's Adventure's real ROM file, the same "prove it with real
captured bytes" technique #130's DQ investigation used for R-Type.

latch2_addr is a plain 19-bit WORD address into bank 0 (pce_sdram_bank2.v
splits it into row/col internally -- see that file's own header comment;
what pce_sdram_bank2_client.v hands it, and what gets captured here, is
already the linear word index, ram_addr[20:2]). sd_data_q's four bytes map
to byte_addr+0..3 in little-endian lane order, matching rom_loader.v's own
rom_do byte-select mux (byte0=bits[7:0], byte1=[15:8], byte2=[23:16],
byte3=[31:24]).

Usage:
    python3 round23_check_bonk.py "roms/Bonk's Adventure (U).pce" capture.csv
"""
import sys

def main():
    if len(sys.argv) != 3:
        print(f"usage: {sys.argv[0]} <rom.pce> <capture.csv>")
        sys.exit(1)

    rom_path, csv_path = sys.argv[1], sys.argv[2]
    with open(rom_path, 'rb') as f:
        rom = f.read()
    print(f"ROM loaded: {len(rom)} bytes from {rom_path}")

    total_words = 0
    total_bytes = 0
    mismatches = []
    seen_addrs = set()

    with open(csv_path, 'r') as f:
        for line in f:
            line = line.strip()
            if not line or line.startswith('addr') or not line.startswith('0x'):
                continue
            parts = line.split(',')
            if len(parts) < 4 or parts[1] != 'ROM':
                continue
            addr = int(parts[0], 16)
            wrec = int(parts[2], 16)
            data = int(parts[3], 16)

            byte_addr = addr * 4
            if byte_addr + 4 > len(rom):
                continue  # outside the real ROM's own size -- ignore
            seen_addrs.add(addr)
            total_words += 1
            for lane in range(4):
                got  = (data >> (lane * 8)) & 0xFF
                want = rom[byte_addr + lane]
                total_bytes += 1
                if got != want:
                    mismatches.append((byte_addr + lane, got, want, wrec))

    print(f"real ROM samples captured: {total_words} words ({len(seen_addrs)} distinct addresses), "
          f"{total_bytes} bytes checked")
    print(f"mismatches: {len(mismatches)}")
    if mismatches:
        print("first 32 mismatches (byte_addr, got, want, write_recent_last4cyc):")
        for addr, got, want, wrec in mismatches[:32]:
            print(f"  0x{addr:06x}  got=0x{got:02x}  want=0x{want:02x}  write_recent={wrec:04b}")
        # A mismatch that only ever appears with write_recent != 0 hints at
        # the read-after-write DQ-bus spacing / #121 timing class; one that
        # appears with write_recent==0 too points elsewhere.
        with_w = sum(1 for _, _, _, w in mismatches if w != 0)
        print(f"mismatches with a recent write (last 4 clk_ram cycles) nearby: {with_w}/{len(mismatches)}")
    else:
        print("PASS -- every captured byte matches Bonk's real ROM content exactly. "
              "The corruption Dennis saw on screen did not show up in this capture window; "
              "either it's rarer than this sample caught, or it manifests downstream of "
              "this exact tap (VDC/graphics decode) rather than in the ROM byte itself.")

if __name__ == '__main__':
    main()
