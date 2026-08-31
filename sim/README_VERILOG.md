# The Verilog side of the simulation

`sim/pce_tb.vhd` (GHDL) covers the **VHDL core** and deliberately stubs the ROM
as a flat array with `ROM_RDY` tied high. Its own README says the stub *"cannot
reproduce that bug class"* about the Verilog ROM path.

**Every fault found on 2026-08-31 lived in exactly what it stubs.** This
testbench covers that gap.

## What it instantiates

Real `rom_loader` (with its internal `flash_reader`), real `pce_sdram_ctrl`,
real `source/nanomig/sdram.sv`, against:

- `sim/flash_model.v` — SPI mode 0, command `0x03` + 24-bit address, streaming.
  **It answers as fast as it is clocked**, like the real part, so a consumer
  with no back-pressure drops bytes here exactly as it does on hardware.
- `sim/sdram_model.v` — 32-bit SDR SDRAM that **enforces DQM**. A masked write
  that touches a lane it was told to leave alone, or misses one it was told to
  write, leaves evidence. Unwritten cells read `DEADBEEF`, never zero: **zero is
  a plausible ROM byte and would hide a missing write.**

The assertion is the blunt one: **every byte written must read back**, checked
through the CPU port against the real image.

## Running

```sh
python3 -c "d=open('roms/game.pce','rb').read(); \
  open('sim/game.hex','w').write('\n'.join('%02x'%b for b in d)+'\n')"

# 8 KB, seconds -- the faults appear in the first few KB or not at all
iverilog -g2012 -DSHORT -o sim/romload_short.vvp -I rtl \
  sim/tb_romload.v rtl/rom_loader.v rtl/flash_reader.v rtl/pce_sdram_ctrl.v \
  source/nanomig/sdram.sv sim/sdram_model.v sim/flash_model.v
vvp sim/romload_short.vvp

# full 256 KB: drop -DSHORT. Much slower.
```

`brew install icarus-verilog`. `-g2012` is required for `sdram.sv`, and it makes
`expect` a reserved word — the golden array is called `golden` for that reason.

## Two traps, both already paid for

**Waveforms are off unless you compile with `-DDUMP`.** An unguarded
`$dumpvars` produced a **2 GB VCD in under two minutes** and filled the project
drive. When you do want one it writes to `pcehero_sim/`.
`docs/SIM_NOTES.md` records the same flood on the VHDL side.

**`sdram.sv` declares `ack` and `p2_ack` with no reset.** In simulation they
start as `X`, `~X` is `X`, and they never become real; `pce_sdram_ctrl`'s
`p2_done = (p2_ack != p2_ack_d)` is then `X`, never true, and **every access
hangs waiting for an acknowledge that cannot arrive** while `sdram.sv` runs
complete cycles throughout. Only the handshake is dead.

The bench seeds them at time zero. **Do not "fix" this in `sdram.sv`** — real
flops power up defined, the hardware build does not need it, and this project
already has a standing rule against changing functional RTL underneath a working
build to satisfy a simulation-only artefact (see `sim/README.md` on
`rtl/huc6260.vhd`, which is the same trap in VHDL).

**When a simulation hangs on a handshake, suspect an unreset register before you
suspect the logic.**
