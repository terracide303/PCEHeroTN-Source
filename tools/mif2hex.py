#!/usr/bin/env python3
"""
mif2hex.py - convert an Altera .mif memory image to a plain hex file.

rtl/dpram.vhd initialises from one hex word per line; Gowin will not read a
.mif. Only two instances in the PC Engine core need this -- the boot palette
(huc6260_palette_init.mif, 512 x 9) and the PSG volume table
(HUC6280/voltab.mif, 4096 x 24).

It handles the parts of the .mif format those two files actually use:
single addresses, [a..b] ranges, and a DEFAULT/OTHERS fill. It deliberately
does NOT try to be a general .mif parser -- anything it does not recognise is
an error rather than a silent skip, because a quietly wrong volume table
produces sound that plays and is subtly wrong, which is far harder to find
than a crash.

Verifies what it wrote: every line is read back, checked for width, and the
count compared against DEPTH.

Usage:
    tools/mif2hex.py source/mister/HUC6280/voltab.mif rtl/data/voltab.hex
"""

import re
import sys


def parse_mif(text):
    def header(name, default=None):
        m = re.search(rf"\b{name}\s*=\s*(\w+)\s*;", text, re.I)
        if not m:
            if default is None:
                raise SystemExit(f"mif2hex: no {name} in header")
            return default
        return m.group(1)

    width = int(header("WIDTH"))
    depth = int(header("DEPTH"))
    addr_radix = header("ADDRESS_RADIX", "HEX").upper()
    data_radix = header("DATA_RADIX", "HEX").upper()

    bases = {"HEX": 16, "DEC": 10, "BIN": 2, "OCT": 8, "UNS": 10}
    if addr_radix not in bases or data_radix not in bases:
        raise SystemExit(f"mif2hex: unsupported radix {addr_radix}/{data_radix}")
    abase, dbase = bases[addr_radix], bases[data_radix]

    body = re.search(r"CONTENT\s+BEGIN(.*?)\bEND\b", text, re.I | re.S)
    if not body:
        raise SystemExit("mif2hex: no CONTENT BEGIN ... END block")

    mem = [None] * depth

    for raw in body.group(1).split(";"):
        entry = re.sub(r"--.*?$|%.*?%", "", raw, flags=re.M | re.S).strip()
        if not entry:
            continue
        if ":" not in entry:
            raise SystemExit(f"mif2hex: cannot parse entry {entry!r}")

        addr_part, val_part = (p.strip() for p in entry.split(":", 1))
        value = int(val_part, dbase)
        if value >= (1 << width):
            raise SystemExit(f"mif2hex: value {val_part} wider than WIDTH={width}")

        rng = re.fullmatch(r"\[\s*(\w+)\s*\.\.\s*(\w+)\s*\]", addr_part)
        if rng:
            lo, hi = int(rng.group(1), abase), int(rng.group(2), abase)
            for a in range(lo, hi + 1):
                mem[a] = value
        elif addr_part.upper() in ("DEFAULT", "OTHERS", "[OTHERS]"):
            for a in range(depth):
                if mem[a] is None:
                    mem[a] = value
        else:
            mem[int(addr_part, abase)] = value

    filled = sum(1 for v in mem if v is not None)
    return width, depth, [0 if v is None else v for v in mem], filled


def main():
    if len(sys.argv) != 3:
        raise SystemExit(__doc__)
    src, dst = sys.argv[1], sys.argv[2]

    with open(src, encoding="utf-8", errors="replace") as f:
        width, depth, mem, filled = parse_mif(f.read())

    nibbles = (width + 3) // 4
    with open(dst, "w", encoding="utf-8") as f:
        for v in mem:
            f.write(f"{v:0{nibbles}x}\n")

    # read back, because "it wrote a file" is not "it wrote the right file"
    with open(dst, encoding="utf-8") as f:
        lines = [ln.strip() for ln in f if ln.strip()]
    assert len(lines) == depth, f"wrote {len(lines)} words, expected {depth}"
    assert all(len(ln) == nibbles for ln in lines), "ragged word width"
    assert [int(ln, 16) for ln in lines] == mem, "read-back mismatch"

    unset = depth - filled
    print(f"{src} -> {dst}")
    print(f"  {depth} words x {width} bits ({nibbles} hex digits), verified")
    if unset:
        print(f"  note: {unset} addresses had no entry and were written as zero")


if __name__ == "__main__":
    main()
