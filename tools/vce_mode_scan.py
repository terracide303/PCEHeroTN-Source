#!/usr/bin/env python3
"""Static scan: which VCE dot-clock modes does each ROM set?  (#171/#172)

Looks for LDA/LDX/LDY #imm immediately followed by STA/STX/STY $0400 (the VCE
control register, CR bits 1:0 = dot clock: 0=5.37, 1=7.16, 2/3=10.74 MHz).
A LEAD, not proof: misses writes from tables or other addressing modes, and a
game setting two modes may do so on different screens, not mid-frame.
Usage: vce_mode_scan.py <rom dir>
"""
import collections, os, re, sys

for root, _, files in os.walk(sys.argv[1]):
    for f in sorted(files):
        if not f.lower().endswith(('.pce', '.sgx')) or re.search(r'\[(a|b|h|t|o|f|p)\d*\]', f):
            continue
        d = open(os.path.join(root, f), 'rb').read()
        modes = collections.Counter()
        for m in re.finditer(rb'(?:\xA9(.)\x8D|\xA2(.)\x8E|\xA0(.)\x8C)\x00\x04', d, re.S):
            modes[[g for g in m.groups() if g is not None][0][0] & 3] += 1
        print(f"{str(sorted(modes)):14} {f}")
