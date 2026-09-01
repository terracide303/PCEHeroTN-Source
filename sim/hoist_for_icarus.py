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
out = (body[:start+1]
       + ["", "// [generated] module-level declarations hoisted for Icarus.",
          "// The file in rtl/ is protected and untouched."]
       + decls + [""] + body[start+1:])
open(sys.argv[2], 'w').write('\n'.join(out))
print(f"hoisted {len(decls)} declarations -> {sys.argv[2]}")
