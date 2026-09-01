#!/usr/bin/env python3
"""Produce an Icarus-compatible copy of a module with declarations hoisted.

Icarus rejects declaration-after-use; Gowin accepts it. rtl/memory_ctrl.v is
protected and must not be edited, so the bench compiles a generated copy.

    python3 sim/hoist_for_icarus.py rtl/memory_ctrl.v /tmp/memory_ctrl_sim.v
"""
import re, sys
src = open(sys.argv[1]).read().split('\n')
start = next(i for i, l in enumerate(src) if l.strip().startswith(');'))
decls, body = [], []
for i, l in enumerate(src):
    if i > start and re.match(r'^(reg|wire)\b[^;]*;\s*(//.*)?$', l.strip()):
        decls.append(l)
    else:
        body.append(l)
# **READ CAPTURE: SdrDat -> IO_sdram_dq, on the read-latch lines only.**
#
# memory_ctrl latches read data from SdrDat, its own OUTPUT register, which is
# driven to 32'bz during a read. The pad IO_sdram_dq is referenced exactly once
# in the file and it is a drive (`assign IO_sdram_dq = SdrDat;`). So in Icarus
# every read returns zz and the read path cannot be tested at all.
#
# This is NOT our divergence: MSXnano-MiSTle/fpga/src/memory.v:52,424 is
# identical and ships working Gowin hardware, so the tool resolves that read to
# the pad. This substitution makes the simulation do what the silicon does.
#
# Sim-only, in the generated copy. rtl/ is untouched and stays protected.
LATCH = re.compile(r'^\s*(RamDbiW|RamDbi|vram_dout)\s*<=')
n_read = 0
for i, l in enumerate(body):
    if LATCH.match(l) and 'SdrDat' in l:
        body[i] = l.replace('SdrDat', 'IO_sdram_dq')
        n_read += 1
assert n_read == 6, f"expected 6 read-latch lines, rewrote {n_read} -- memory_ctrl.v changed shape"

out = (body[:start+1]
       + ["", "// [generated] module-level declarations hoisted for Icarus.",
          "// The file in rtl/ is protected and untouched."]
       + decls + [""] + body[start+1:])
open(sys.argv[2], 'w').write('\n'.join(out))
print(f"hoisted {len(decls)} declarations, "
      f"rewrote {n_read} read latches to the pad -> {sys.argv[2]}")
