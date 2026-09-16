#!/usr/bin/env python3
# #112 -- reconstruct the client's TRUE row from a pcehero_sdtest2 GAO capture's
# cap20_rom_addr/cap20_wram_addr columns, accounting for the bits GAO's own
# sparse-attach failures (r20_plan.md "Fix attempt 6") never captured, instead
# of assuming those missing bits are zero.
#
# WHY THIS EXISTS: docs/SDRAM_PORT.md's round-20/21 write-up claimed the
# "frozen row" seen on cap20_sd_addr does NOT match either client's real
# address ("ROM's real address range maps to row 31 (p1) / row 9 (p2)...").
# No derivation for those numbers is shown anywhere in the repo. Re-deriving
# them properly -- by brute-forcing every value consistent with the KNOWN
# captured bits, then keeping only the ones consistent with the client
# incrementing by exactly 1 between successive same-channel ACTIVATEs (the
# access pattern pcehero_sdtest2_top.v's own FSM guarantees, confirmed by
# ras1_port never showing PORT_REFRESH in any of these captures) -- gives a
# CANDIDATE SET, not a single value, because the row-level bits GAO never
# attached (round 20: cap20_rom_addr/wram_addr lose 6 of 19 bits each) are
# genuinely unconstrained UNLESS the sweep crosses a row boundary inside the
# capture window. Usage:
#
#   python3 tools/gao_row_reconstruct.py docs/captures/rNN_gao_pX.csv [...]
#
# Prints, per file: the frozen row on cap20_sd_addr, and whether it appears
# in the reconstructed candidate set for each channel's real address.

import sys
from collections import Counter

CMD_ACTIVE = 0b011
PORT_ROM, PORT_WRAM = 1, 2


def load(path):
    with open(path, newline='') as f:
        lines = f.readlines()
    header_line = lines[1].strip()
    cols = [c.strip() for c in header_line.split(',') if c.strip() != '']
    data_rows = []
    for line in lines[2:]:
        line = line.strip()
        if not line:
            continue
        vals = [v.strip() for v in line.split(',') if v.strip() != '']
        data_rows.append(vals)
    return cols, data_rows


def analyze(path):
    print("=" * 70)
    print(path)
    cols, data_rows = load(path)

    def col_idx(name):
        return cols.index(name)

    def bits_to_int(row, base, width):
        bits = [row[col_idx(f"{base}[{i}]")] for i in range(width - 1, -1, -1)]
        s = ''.join(bits)
        if 'X' in s or 'Z' in s:
            return None
        return int(s, 2)

    def bit_val(row, name):
        v = row[col_idx(name)]
        return None if v in ('X', 'Z') else int(v)

    activates = []
    for i, row in enumerate(data_rows):
        if bits_to_int(row, 'cap20_sd_cmd', 3) == CMD_ACTIVE:
            activates.append({'i': i, 'ras_port': bits_to_int(row, 'cap20_ras1_port', 2),
                               'sd_addr': bits_to_int(row, 'cap20_sd_addr', 11)})

    frozen_row = Counter(a['sd_addr'] for a in activates).most_common(1)[0][0]
    print(f"ACTIVATE events: {len(activates)}  frozen cap20_sd_addr = {frozen_row}"
          f"  (distinct values: {dict(Counter(a['sd_addr'] for a in activates))})")

    rom_bits = sorted(int(c.split('[')[1][:-1]) for c in cols if c.startswith('cap20_rom_addr['))
    wram_bits = sorted(int(c.split('[')[1][:-1]) for c in cols if c.startswith('cap20_wram_addr['))

    def known_bits_of(row, base, bit_list):
        return {b: bit_val(row, f"{base}[{b}]") for b in bit_list}

    def matches(value, known):
        return all(v is None or ((value >> b) & 1) == v for b, v in known.items())

    def solve_base(events, maxaddr=2 ** 19):
        if not events:
            return []
        candidates = [v for v in range(maxaddr) if matches(v, events[0])]
        return [b0 for b0 in candidates
                if all(matches(b0 + k, ev) for k, ev in enumerate(events))]

    for label, port, base_col, bits in (
            ("ROM", PORT_ROM, 'cap20_rom_addr', rom_bits),
            ("WRAM", PORT_WRAM, 'cap20_wram_addr', wram_bits)):
        events = [known_bits_of(data_rows[a['i']], base_col, bits)
                  for a in activates if a['ras_port'] == port]
        bases = solve_base(events)
        rows = sorted(set(b >> 8 for b in bases))
        print(f"  {label}: {len(events)} events, {len(bases)} address candidates "
              f"consistent with +1-per-access continuity -> rows {rows}")
        print(f"    frozen row {frozen_row} in candidate set? {frozen_row in rows}")


if __name__ == '__main__':
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    for p in sys.argv[1:]:
        analyze(p)
