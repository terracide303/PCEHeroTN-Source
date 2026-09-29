#!/usr/bin/env python3
"""Un-reverse a bit-reversed US HuCard dump so it boots on PCEHeroTN (#150).

US TurboGrafx-16 HuCards have their data lines wired bit-reversed, so a raw
dump of one has every byte's bits in reverse order. MiSTer does not detect
this either: it offers a manual OSD toggle, "ROM Data Swap"
(TurboGrafx16.sv, romwr_d = status[3] ? bit-reversed : ioctl_dout). PCEHeroTN
has no such toggle -- fix the file once on the PC instead.

Detection: the reset vector is the last two bytes of the first 8K bank
(image offset 0x1FFE, after any 512-byte copier header). Bank 0 is mapped at
$E000 on reset, so a good image has a vector >= $E000. If the raw vector is
not and the reversed one is, the file is bit-reversed.

    python3 tools/pce_unreverse.py "Cadash (U).pce"   # writes "Cadash (U) [unrev].pce"
"""
import sys
from pathlib import Path

REV = bytes(int(f"{b:08b}"[::-1], 2) for b in range(256))


def vectors(data):
    hdr = 512 if len(data) & 0x200 else 0
    lo, hi = data[hdr + 0x1FFE], data[hdr + 0x1FFF]
    return hdr, (hi << 8) | lo, (REV[hi] << 8) | REV[lo]


def main(path):
    src = Path(path)
    data = src.read_bytes()
    hdr, raw, rev = vectors(data)
    print(f"{src.name}: {len(data)} bytes, header {hdr}, vector raw ${raw:04X}, reversed ${rev:04X}")
    if raw >= 0xE000:
        print("already fine, nothing written")
        return 0
    if rev < 0xE000:
        print("neither vector is sane -- not a bit-reversal problem, nothing written")
        return 1
    dst = src.with_name(f"{src.stem} [unrev]{src.suffix}")
    dst.write_bytes(data[:hdr] + data[hdr:].translate(REV))
    print(f"bit-reversed dump, wrote {dst.name}")
    return 0


if __name__ == "__main__":
    if len(sys.argv) != 2:
        sys.exit(__doc__)
    sys.exit(main(sys.argv[1]))
