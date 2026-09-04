# PCEHeroTN GHDL simulation

Pure-VHDL testbench for the PC Engine interrupt/boot path, per `docs/SIM_PLAN.md`.
Instantiates `work.pce_top` (`rtl/pce_top_extram.vhd`) directly, with everything
Verilog (SDRAM, ROM loader, HDMI) replaced by simple VHDL stubs. See
`docs/SIM_NOTES.md` for status and findings; this file is just how to run it.

## Toolchain

GHDL, mcode backend. Installed on the Windows PC via:

```
winget install ghdl.ghdl.ucrt64.mcode
```

`ghdl.exe` lands under WinGet's package cache, not on PATH by default in a
fresh shell:

```
<your home>\AppData\Local\Microsoft\WinGet\Packages\ghdl.ghdl.ucrt64.mcode_Microsoft.Winget.Source_8wekyb3d8bbwe\bin\ghdl.exe
```

Add that directory to PATH for the session, or reference the full path.

## Analyzing (`ghdl -a`)

Order matters -- GHDL requires each file's dependencies already analyzed into
the work library. This mirrors `build_rom.tcl`'s VHDL subset, in dependency
order (its own file order doesn't matter to Gowin, but does to GHDL):

```
ghdl -a --std=08 -frelaxed -fsynopsys --workdir=sim\work ^
  rtl\init_pkg.vhd ^
  rtl\dpram.vhd rtl\dprom.vhd ^
  rtl\huc6270.vhd rtl\psg.vhd rtl\cd_stub_mist.vhd ^
  rtl\huc6260.vhd source\mist\huc6202.vhd ^
  source\mister\CEGen.vhd ^
  source\mister\HUC6280\HUC6280_PKG.vhd ^
  source\mister\HUC6280\AddSubBCD.vhd ^
  source\mister\HUC6280\HUC6280_AG.vhd ^
  source\mister\HUC6280\HUC6280_ALU.vhd ^
  source\mister\HUC6280\HUC6280_MC.vhd ^
  source\mister\HUC6280\HUC6280_CPU.vhd ^
  source\mister\HUC6280\HUC6280.vhd ^
  rtl\pce_top_extram.vhd ^
  sim\pce_tb.vhd
```

Flags, and why each is needed:
- `--std=08 -frelaxed`: `--std=93` rejects `2**addr_width-1` as a computed
  array bound in `rtl/dpram.vhd`/`rtl/dprom.vhd`.
- `-fsynopsys`: several files (`rtl/psg.vhd`, `source/mist/huc6260.vhd`,
  `source/mist/huc6202.vhd`, `rtl/pce_top_extram.vhd`) use the non-standard
  Synopsys `std_logic_unsigned`/`std_logic_arith` packages.

Expect three harmless warnings (`type of a shared variable must be a
protected type`) for the ROM/VRAM stub storage and `dpram`'s internal RAM --
`-frelaxed` permits plain shared variables instead of requiring protected
types; this is fine for a single-writer simulation model.

## Elaborating (`ghdl -e`)

```
ghdl -e --std=08 -frelaxed -fsynopsys --workdir=sim\work pce_tb
```

Expect two harmless warnings: `GAMEGENIE`/`CODES` and `AC`/`ARCADE_CARD` are
unbound, because the Game Genie and Arcade Card Verilog components aren't
part of this VHDL-only file list. Neither is exercised by the boot path
under test.

**Known GHDL gotcha**: VHDL-2008 external names (`<< signal .path : type >>`)
that reach into `dut`'s internals must be declared in a `block` statement
placed *after* `dut`'s instantiation in the architecture body -- not in the
architecture's top-level declarative region, which elaborates before any
instantiation and fails with `component instance "dut" is not yet
elaborated"`. `pce_tb.vhd`'s `obs` block is built this way; keep any new
external-name aliases inside it (or another block that also comes after
`dut`).

## Running (`ghdl -r`)

```
ghdl -r --std=08 -frelaxed -fsynopsys --workdir=sim\work pce_tb -gROM_PATH=roms/game.pce --ieee-asserts=disable
```

**Run-option placement matters to GHDL**: `--std=08 -frelaxed -fsynopsys`
must come *before* the toplevel unit name (`pce_tb`), matching `-a`/`-e`.
`-g<NAME>=<value>` generic overrides and `--ieee-asserts=...` are simulation
options and must come *after* it -- GHDL rejects them before the toplevel
with "if the option is a simulation option, place it after toplevel unit".

`roms/game.pce` (R-Type II) is committed in this private repo -- see
`roms/README.md`. Point `ROM_PATH` at any other `.pce` you drop in `sim/`
instead if you want (that path stays gitignored); the testbench checks
R-Type II's reset vector (`$1FFE`/`$1FFF` = `27 E1`) as a sanity print but
only warns, not fails, if it doesn't match.

**`--ieee-asserts=disable` is effectively required for a real run**, not
optional: an unrelated flood of `std_logic_arith` "'U'|'X'... in an
arithmetic operand" warnings (harmless -- see `docs/SIM_NOTES.md`'s
"Log flood" note) starts almost immediately and will produce tens of GB of
log for the default `SIM_CYCLES` if left enabled. It doesn't affect the
values this testbench's own `report`s observe; the values that matter
(`PC`, `CPU_A`, `ROM_A`, VDC registers, etc.) come through clean either way.

Useful generic overrides (`-g<NAME>=<value>`):
- `VRAM_INIT=garbage` -- deterministic LFSR-filled VRAM instead of zeros
  (the plan's step 6 experiment; currently deprioritized -- see SIM_NOTES).
- `SIM_CYCLES=<n>` -- how many `clk_sys` cycles to run past reset release
  (default 4,000,000).
- `ROM_LATENCY=<n>` -- add `n` cycles of registered ROM read latency, to
  confirm an answer isn't an artefact of the default "infinitely fast ROM."
- `TIQ_INJECT=<1|2>` -- #81: force the 6280 timer live (`TMR_EN`), and for
  `=2` also assert `TMR_IRQ` and hold `P(FLAG_I)='0'` for one taken IRQ, once
  PC is past the reset-routine `TAI` at `$E140`. An **injected premise** for
  r9_analysis.md's crash hypothesis, not a hardware observation.
  **Blind spot:** the bench clears work RAM to `0` and the 6280 timer vector
  `$FFFA` points at a real ROM handler (`$E23A`), so "a timer IRQ dispatched
  through an uninitialised RAM vector" -- the thing r9 needs -- cannot happen
  here. A clean result (CPU reaches `$F3xx`, no `$E231` BRK loop) refutes the
  timer-vector path but says nothing about the IRQ1/BRK dispatch through stale
  `$32xx`/`$20xx` RAM. `sim/run_r9tiq.sh`; `docs/SIM_NOTES.md` 2026-09-04 (#81).
- `TIQ_FLAGI_CYCLES=<n>` -- cap on the mode-2 `FLAG_I`/`TMR_IRQ` force window
  (default 400; kept under the ~570-cycle branch-free stretch before `$F3xx`).

Reports print to stdout via VHDL `report`; redirect to a file to keep a log:

```
ghdl -r --std=08 -frelaxed -fsynopsys --workdir=sim\work pce_tb -gROM_PATH=roms/game.pce --ieee-asserts=disable > sim\run.log 2>&1
```

(`sim/*.log` is gitignored -- never commit a run log; per `docs/SIM_NOTES.md`
a full-length run currently freezes partway through, but the log up to that
point is still a few hundred KB, not the tens-of-GB flood above.)

If no `.pce` is present, `rom_load_proc` reports `severity failure` and the
run halts immediately at time 0 -- expected, not a bug.

## What's stubbed, and why it caps what this sim can prove

- **ROM**: a flat 256KB array, `ROM_DO <= rom_mem(ROM_A)` with `ROM_RDY`
  tied high (no cache, no line-hit logic, no multi-cycle fetch at all).
  The real hardware ROM path (`rtl/rom_loader.v`) has a cache with its own
  fetch/ready timing -- that's exactly where the `rom_rdy` cache-miss race
  bug lived (fixed in commits `01ad78d`/`d4625e9`). **This stub cannot
  reproduce that bug class**; it's Verilog and out of this pure-VHDL sim's
  scope by design (see `docs/SIM_PLAN.md`). `rom_fetch_check` in
  `pce_tb.vhd` checks a narrower thing: whether the VHDL side alone (CPU
  address generation, MPR mapping, HuC6280 core) ever requests a byte
  inconsistent with what an infinitely-fast, cache-free ROM would return.
  A clean result answers that question; it says nothing about whether the
  Verilog-side bug class is fully gone in general (hardware testing already
  covers that separately).
- **VRAM0**: a 32K x 16 array with one cycle of registered read latency
  (matching the real SDRAM path's timing shape), initialized to zeros or a
  deterministic LFSR pattern via `VRAM_INIT`.
- **Backup RAM, CD, Arcade Card, Game Genie, HDMI**: tied off / unbound.
  Not exercised by the boot path under test (`LITE=1`, `WITH_CD=0`).

## Deviation from the plan: COLD_RESET duration

`docs/SIM_PLAN.md` cites 32768 clocks as the required `COLD_RESET` duration.
That number traces to an unrelated comment (VRAM word count in
`rtl/pcehero_rom_top.v`'s `VRAM_BRAM` array), not an actual requirement.
The real minimum is `pce_top_extram.vhd`'s internal work-RAM clear sweep,
driven by a free-running 13-bit `CLR_A` counter (8192 entries, work RAM's
real size). `pce_tb.vhd` uses `RESET_CYCLES = 40_000`, well past the real
8192-cycle minimum. Separately: VRAM itself is **not** cleared by
`COLD_RESET` in this design at all, regardless of duration -- directly
relevant to the (deprioritized) zeros-vs-garbage VRAM experiment.


## rtl/huc6260.vhd -- a simulation-only override

The analysis list above uses **`rtl/huc6260.vhd`, not `source/mist/huc6260.vhd`.**

MiST's version has no reset on the video-counting process, so `H_CNT`, `V_CNT`,
`CLKEN_CNT` and `CLKEN_FF` have no defined power-up value. Under GHDL they stay
`'U'` forever, every CLKEN arming condition compares against them, `DCK_CE`
never asserts, and the CPU freezes on its first VRAM write because huc6270's
VRAM-write-completion path is gated entirely on `DCK_CE`.

`rtl/huc6260.vhd` adds the reset, copied from `source/mister/huc6260.vhd`,
which already does exactly this. Not an invention -- the known-good
implementation.

**It is deliberately NOT in `build_rom.tcl`.** The hardware build boots about
half the time, and changing functional RTL underneath a working build to fix a
simulation-only artefact is how a known-good state gets lost. Real flops power
up defined, so hardware does not need it. Promote it only as a deliberate,
separately measured change.
