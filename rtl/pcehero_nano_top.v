//
// pcehero_nano_top.v - THE REAL BUILD. The PC Engine on NanoMig's SDRAM
// controller.
//
// **A patched copy of pcehero_rom_top.v, deliberately, so build_rom.tcl's
// reference design is not touched.** That build is the only configuration
// that has ever put a picture on screen and it stays the baseline until this
// one is proven better. The two converge again -- and the old one goes --
// once that happens.
//
// FOUR CHANGES FROM pcehero_rom_top.v, AND NOTHING ELSE:
//
//   1. memory_ctrl replaced by pce_sdram_ctrl, which puts the VDC and the
//      CPU on SEPARATE ports of NanoMig's controller instead of making them
//      fight over one. #86/#24: the controller derives its `sync` from
//      `video_ce` with its own free-running failsafe, so `pce_slots` and the
//      `frp_*` phase generator are both gone from this build -- nothing here
//      is keyed to a phase corner a game can make stop existing.
//
//   2. The SDRAM chip is clocked from clk_ram_sdram -- 270 degrees shifted.
//      Read out of NanoMig; see clocks.v. Unshifted cost one bad word in
//      millions, measured on hardware.
//
//   3. VRAM0_RD is wired through to the controller. memory_ctrl never had
//      it and so issued a VRAM access in every VDP slot whether the VDC
//      wanted one or not. With it, idle slots fall through to the CPU.
//
//   4. rom_loader gets DUMMY_READ = 1: a throwaway read between the ROM copy
//      and the verify. The first read after a long write burst is unreliable
//      -- bus turnaround, measured -- and sdram_ok had been landing on
//      exactly that read.
//
// WHAT SUCCESS LOOKS LIKE, AND WHAT PARTIAL SUCCESS LOOKS LIKE
// -----------------------------------------------------------
// The two halves fail independently, which is the useful part.
//
// The CPU half is forgiving: ROM_RDY stalls the HuC6280, so it works
// regardless of how the slots land. Expect MAX_AR to reach $13 -- a full VDC
// init -- and expect it on EVERY boot rather than half of them. That is the
// result this whole exercise is for.
//
// The VDC half is the fussy one: it cannot be stalled. A wrong or absent
// picture with a healthy MAX_AR is a PASS for the memory work and a tuning
// job for the video slot, not a failure of this build.
//
// UNTESTED. No Gowin build has been run.
//
//
// pcehero_rom_top.v - phase 1.4: a real HuCard, from flash into SDRAM.
//
// The extram core, with its VDC output routed through rtl/pce_scandoubler.v
// (#106: console-timed) into a bare DVI encoder.
//
// **VRAM is now real.** It lives in SDRAM, reached through rtl/memory_ctrl.v
// -- MSXHeroTN's controller, proven on this board, with its VRAM port widened
// to 16-bit writes -- with rtl/pce_slots.v generating the four-phase memory
// cycle the controller expects, aligned to the VDC's dots.
//
// That frees 32 of the 46 block RAMs, which is what makes room for everything
// still to come: the ROM loader, the OSD, the SD path.
//
// **And the ROM is real.** rtl/rom_loader.v copies a HuCard out of the Tang's
// own flash into SDRAM at start-up, holding the core in reset while it does,
// then serves the CPU's fetches from there.
//
// So for the first time the CPU has real code. It should program the VDC, set
// up a palette, and draw something -- which means **this is the build where a
// blank centre stops being expected and starts being a fault.**
//
// The ROM must be in flash first:
//
//     openFPGALoader -b tangnano20k --external-flash -o 0x400000 game.pce
//
// 0x400000 is clear of the bitstream (below 0x0E0000) and of MSXHeroTN's BIOS
// pack and settings, so one board can hold both.
//
// UNTESTED. No Gowin build has been run.
//

module pcehero_nano_top (
    input  wire       ex_clk_27m,

    // boot flash, where the HuCard lives
    output wire       mspi_cs,
    output wire       mspi_sclk,
    output wire       mspi_mosi,
    input  wire       mspi_miso,

    // SDRAM
    output wire        O_sdram_clk,
    output wire        O_sdram_cke,
    output wire        O_sdram_cs_n,
    output wire        O_sdram_cas_n,
    output wire        O_sdram_ras_n,
    output wire        O_sdram_wen_n,
    inout  wire [31:0] IO_sdram_dq,
    output wire [10:0] O_sdram_addr,
    output wire [1:0]  O_sdram_ba,
    output wire [3:0]  O_sdram_dqm,

    output wire       tmds_clk_p,
    output wire       tmds_clk_n,
    output wire [2:0] tmds_data_p,
    output wire [2:0] tmds_data_n,

    output wire [5:0] led,

    // S1 user button (Tang Nano 20K pin 88), active low. Originally the
    // only manual reset this board has -- see "S1 -- the manual CPU reset"
    // below -- and `s1_core_rst` was dropped from `reset_n` entirely by the
    // #75 fix (same section), so `s1_db` looked free. #32 tried reusing it
    // as the joypad's Run input at Dennis's direction (2026-09-22) and
    // reverted the SAME session: the game hung every boot within ~2-3s,
    // before any button press -- the exact shape #75's own real-hardware
    // finding on THIS pin predicts (glitches low during the boot ROM-copy
    // window, the debounce latches that as held and never recovers), just
    // now visible as Run appearing permanently pressed instead of a false
    // reset. **Do not wire S1 into anything read during/near boot without a
    // debounce that's actually proven resistant to that window** -- the
    // plain majority-filter idea #75 floated (never implemented) is the
    // starting point if this pin is needed again.
    //
    // #177, 2026-09-30: THE "ACTIVE LOW" ABOVE IS THE SUSPECT, not the pin.
    // S2 was measured ACTIVE-HIGH on this board (#32, .cst), and NanoMig
    // (source/nanomig/nanomig-hdmi/tang_nano20k_top.sv:25/:513, a working
    // core on this board) feeds raw S1 to the companion as active-high. If
    // S1 is active-high, a released S1 reads LOW all the time -- which is
    // exactly #75's "reads low during the ROM copy" and #32's "Run
    // permanently pressed", with no noise needed. S1 now opens the OSD
    // (sysctrl buttons[1]) with pressed = pin HIGH; see the #177 block.
    input  wire       s1,

    // S2 user button (Tang Nano 20K pin 87), active low. #32: the joypad's
    // "Run" input (moved here from S1 after a real hang, see above) --
    // stays wired even now the real companion pad (below) is arriving,
    // since #32's own companion note flags Select/Run's real bit position
    // in the companion's "extra buttons" byte as still genuinely unknown
    // (checked against the actual upstream FPGA-Companion protocol doc,
    // not guessed -- docs/PLAN.md #32) -- S2 keeps the game startable
    // without depending on that unresolved byte.
    input  wire       s2,

    // #32: the MiSTeryShield20k's own DB9 joystick port -- a direct,
    // discrete-switch path (NOT through the USB-HID companion at all), so
    // it can prove out the joypad protocol/wiring independently of whether
    // the companion firmware side is working. Pins and bit order cross-
    // checked against MSXnano-MiSTle/fpga/tang9k.cst on the SAME shield
    // (db9[0]=27/[1]=28/[2]=25/[3]=26/[4]=29/[5]=30, all active-low,
    // PULL_MODE=UP) -- and its own real, working joy0_msx logic for which
    // bit is which: db9[2]=Up, db9[1]=Down, db9[4]=Left, db9[3]=Right,
    // db9[0]=Fire1, db9[5]=Fire2. Merged with the companion's joystick0
    // below the same way MSXHeroTN merges its own two sources (an OR in
    // active-high space, same as `~joystick0[i] & db9[j]` is in their
    // active-low one) -- not a new technique.
    input  wire [5:0] db9,

    // #32: companion SPI interface to the Tang Nano 20K's on-board BL616 OR
    // an external MiSTeryShield20k's own RP2040 (Dennis's call, 2026-09-22:
    // RP2040 first, on-board BL616 later -- both use the SAME
    // FPGA-Companion protocol/pins, so this wiring doesn't change either
    // way, only which physical MCU answers it). Pins cross-checked against
    // MSXnano-MiSTle/fpga/tang9k.cst and CoreSwitch's own coreswitch.cst --
    // both already proven on this exact GW2AR-18C package/chip, not new
    // pin assignments.
    //
    // #189: spi_dir (FPGA -> on-board BL616 data) and spi_irqn are now wired
    // the way MiSTeryNano wires them for FPGA Partner (the FPGA-Companion
    // firmware on the Tang's own BL616): spi_dir pin 75, spi_irqn pin 69
    // (MiSTeryNano src/tang/nano20k/atarist.cst). Before #189 spi_dir was
    // left unconnected (copied from MSXHeroTN, whose pin 75 is a DB9 line)
    // and spi_irqn sat on pin 48 -- so the BL616 could send but never read,
    // and never saw an interrupt. The shield's RP2040 is unaffected: it gets
    // data and interrupt on m0s[0] / m0s[4] (fpga_companion.v drives both
    // routes at once, and spi_ext picks the inputs, as MiSTeryNano does).
    input  wire       spi_sclk,
    input  wire       spi_csn,
    input  wire       spi_dat,
    output wire       spi_dir,
    output wire       spi_irqn,
    inout  wire [4:0] m0s,

    // #30/#31: the Tang Nano 20K's own onboard microSD slot. Real pin
    // numbers from MSXnano-MiSTle's own working tang9k.cst (sd_sclk=83,
    // sd_cmd=82, sd_dat0=84, sd_dat1=85, sd_dat2=80, sd_dat3=81) -- that
    // project's own sd_reader.sv (SPI mode, only sdclk/sdcmd/sddat0 ever
    // driven/read) is the same module vendored here, unchanged. sd_dat[3:1]
    // exist only so rom_sdc_loader.v can tie them high (keeps the card out
    // of native 4-bit mode, per that file's own upstream comment) -- never
    // read.
    output wire        sd_sclk,
    inout  wire        sd_cmd,
    inout  wire [3:0]  sd_dat,

    // On-board WS2812 RGB LED data pin. Unused by this core. Driven to a
    // DEFINED low rather than left floating: a floating WS2812 line couples
    // switching noise / ground bounce into a compact PCB and can knock a PLL
    // out of lock -- a class of failure that only shows under certain debug
    // routines. See docs/PARTS_CATALOGUE.md "Board debugging hazards".
    output wire       ws2812
);

assign ws2812 = 1'b0;

wire clk_sys, clk_ram, clk_pixel, clk_pixel_x5, pll_locked;
// 86.4 MHz shifted 270 deg -- the SDRAM CHIP's clock pin, not the logic.
wire clk_ram_sdram;

// #104: clocks_slow (rtl/clocks_slow.v) in place of the protected rtl/clocks.v
// -- same module but 27*25/8 = 84.375 MHz -> clk_sys 42.1875, a frequency route
// B already meets (#103 measured 42.451 vs a 43.2 floor). Instance/internal
// names unchanged so pcehero.sdc's get_pins paths still resolve. Revert = this
// line back to `clocks`, build_nano.tcl back to rtl/clocks.v, WRAM_SDRAM and
// VRAM_BRAM back to 0, pcehero.sdc clk_ram back to 16/5.
clocks_slow clocks_inst (
    .clkin_27m    (ex_clk_27m),
    .clk_sys      (clk_sys),
    .clk_ram      (clk_ram),
    .clk_pixel    (clk_pixel),
    .clk_pixel_x5 (clk_pixel_x5),
    .clk_ram_sdram(clk_ram_sdram),
    .locked       (pll_locked)
);

// Held in reset until the PLL is up. COLD_RESET drives the sweep that clears
// VRAM and work RAM, so it must outlast 32K clocks.
// Power-on reset, deliberately NOT gated on pll_locked.
//
// This previously used `negedge pll_locked` as an asynchronous reset, with
// pll_locked being the AND of BOTH PLLs' lock outputs. Lock signals glitch --
// that is normal behaviour, not a fault -- and ANDing two of them doubles the
// chance of a momentary drop. Every glitch cleared this counter and restarted
// the whole design about 3 ms later, which showed on the board as the ROM
// loader looping forever with `loading` and `rom_ok` blinking fast.
//
// Gating on lock bought nothing anyway: clk_sys is a CLKDIV output off the
// PLL, so it does not run at all until the PLL is locked. The counter cannot
// advance before then, which is exactly the guarantee the gating was for.
reg [17:0] rst_cnt = 0;
always @(posedge clk_sys) begin
    if (!rst_cnt[17]) rst_cnt <= rst_cnt + 1'b1;
end
// TWO resets, and the difference matters.
//
// sys_rst_n releases as soon as the PLLs are up. The SDRAM controller, the
// slot generator and the ROM loader run on it, because the loader needs the
// other two working in order to write the ROM into SDRAM.
//
// reset_n additionally waits for the ROM to be there, and only the PC Engine
// core uses it, so the CPU never sees an empty memory.
//
// Using reset_n for everything was a deadlock: the loader waited for
// memory_ctrl and pce_slots, which it was itself holding in reset. Symptom on
// hardware was `loading` lit forever with the core stuck in reset.
wire sys_rst_n  = rst_cnt[17];

// SDRAM init done, from memory_ctrl. Declared here so it precedes both the
// rom_loader and memory_ctrl instances that share it.
wire mem_ready;
wire [31:0] ram_dout_w;   // full SDRAM word, for the ROM cache

// clk_sys-domain tick, one per controller `sync` (pce_sdram_ctrl.sync_tick_27m).
// The VRAM-clear counter below runs off this -- it is failsafe-backed, so it
// keeps ticking while VIDEO_CE is stalled during the clear. Forward-declared;
// driven by the pce_sdram_ctrl instance further down.
wire mem_sync_tick;
// ---------------------------------------------------------------------------
// VRAM CLEAR PASS
//
// Nothing initialises VRAM. The core's CLR_MEM sweep clears only the sprite
// attribute table (huc6270.vhd:919) and the COLD_RESET sweep in
// pce_top_extram clears only the 8K work RAM. With VRAM in SDRAM it therefore
// comes up as whatever garbage the chip powers on with -- and SDRAM power-up
// contents are genuinely random, the last unexplained source of boot-to-boot
// variation.
//
// Hardware says the boot never writes VDC register $05: CR_WRITTEN dark with
// both self-checks lit (ANY_REG_WR and DCK_SEEN). So the boot diverges before
// it finishes configuring the VDC, and a read of garbage VRAM is a mechanism
// that would do exactly that.
//
// This is what VRAM_BRAM = 1 was meant to achieve. That failed for an
// unrelated reason -- BSRAM at 46/46 left placement no room and the CPU-to-VDC
// write path picked up eleven setup violations (bc849e1). Clearing SDRAM costs
// no block RAM and no timing: one counter, and it runs while the core is
// already held in reset.
//
// 32768 words at one word per controller memory cycle is about 6-12 ms.
//
// **The tick source is the controller's own `sync` (#24, 2026-09-06).** It used
// to be falling edges of a free-running `frp_*` dot-phase generator here -- a
// clk_sys/8 four-phase counter -- which existed only to keep `sync` alive while
// VIDEO_CE was stalled (the sync-death deadlock, GAO round 5). #86 replaced
// that whole scheme: `pce_sdram_ctrl` now derives `sync` from `video_ce` with
// its own free-running failsafe, and exports a clk_sys copy as
// `mem_sync_tick`. Counting that here means the clear advances exactly one
// address per memory cycle the controller actually runs -- and the failsafe
// guarantees it keeps running through the VDC's core-reset stall, so the
// circular deadlock cannot re-form. `frp_*`, `video_dhclk/video_dlclk` and the
// `pce_slots` instance are all gone with this.
// **The clear must not run while the ROM is being copied.** `loading` gates
// both the counter and the writes.
//
// This is what stalled the first build_nano flash. sdram.sv gives the CHIPSET
// port absolute priority over the CPU port -- `if (cs) ... else if (p2_cs)`.
// The clear holds vram_write high for its entire pass, so it claimed every
// slot, and rom_loader (on the CPU port) never got one. The core was never
// released and the CPU never fetched a single byte.
//
// memory_ctrl could not show this: it ALTERNATED between the two clients
// rather than ranking them, so neither could starve the other. The priority is
// a property of the new controller, and this is the first thing to hit it.
//
// **NanoMig solves the same problem the other way round and its way is
// better** -- src/tang/nano20k/top.sv muxes the flash-to-SDRAM copy onto the
// CHIPSET port while the machine is still held in reset:
//
//     wire sdram_cs = !rom_done ? flash_ram_write : ... : sdram_access;
//
// The chipset is not running, so its high-priority port is free and the copy
// gets it. Worth doing properly later; gating the clear is the one-line version
// and it removes the contention entirely, because the two now run in sequence:
// copy, then clear, then release the core.
//
// **#112: this sequencing now lives in rtl/pce_reset_seq.v** (pulled out
// verbatim, sim-proven byte-identical in sim/tb_reset_seq.v's OLD_STYLE case
// against this exact tick source). Turns out `clear_tick` never needs
// `pce_sdram_bank2.v`'s own tick at either SDRAM_BANK2 setting: it comes from
// `memory.sync_tick_27m`, which `pce_sdram_ctrl` derives from `video_ce` with
// its own free-running failsafe, independent of `ram_req`/refresh -- so it
// keeps ticking even with the CPU port forced idle at SDRAM_BANK2=1
// (docs/SDRAM_PORT.md #112). `clear_tick` stays `mem_sync_tick` at both
// settings.
wire        vram_clearing;
wire [15:0] vclr_cnt;
wire        clear_done;
wire        reset_n;

pce_reset_seq reset_seq (
    .clk_sys       (clk_sys),
    .sys_rst_n     (sys_rst_n),
    .loading       (loading),
    .clear_tick    (mem_sync_tick),
    .vram_clearing (vram_clearing),
    .clear_done    (clear_done),
    .vclr_cnt_out  (vclr_cnt),
    .reset_n       (reset_n)
);

// ---------------------------------------------------------------------------
// S1 -- the manual CPU reset. This board has no reset line, and its one USB-C
// carries both board power and the GAO JTAG, so a power-cycle drops the
// analyzer link. That makes the round-8 trigger (o_rom_a == $1FFE, fetched
// once at reset) impossible to arm across a power-cycle. S1 restarts the CPU
// with the cable connected instead: arm the analyzer, press S1, the reset
// vector is re-fetched and the trigger fires.
//
// S1 gates reset_n only -- the SDRAM controller, rom_loader and the VRAM
// clear all run on sys_rst_n and are left alone, so the ROM stays in SDRAM
// and is not re-copied. This is a WARM reset: it re-runs the CPU boot but not
// the flash->SDRAM load or the SDRAM power-on contents. Adequate for the
// o_rom_a boot-stream question; a true cold boot still needs a power-cycle.
//
// Debounced ~1.5 ms (2^16 clk_sys @ ~44 MHz): without it, contact bounce on
// RELEASE would re-assert reset a few times over ~1 ms, and a bounce landing
// mid-capture would corrupt the 1024-sample GAO window.
// **#75: the 2026-09-04 "no active reset" fix (78e3e14) is REVERTED
// 2026-09-05 -- its own premise doesn't survive the debounce's own timing.**
// Outside review (commissioned by Dennis, Gemini, non-leading brief) plus a
// trace of this file: the debounce accepts a new level only after 65536
// CONSECUTIVE cycles of `s1_sync[2] != s1_db` -- any single matching cycle
// resets `s1_cnt`. At clk_sys ~46 MHz that is ~1.4 ms. So `g14_s1db` reading
// `0` in round 14's capture -- taken well over 100 ms after power-on --
// means the pin was GENUINELY, SUSTAINEDLY low for that whole span. A wrong
// power-up value cannot survive that: a truly-released pin (`PULL_MODE=UP`)
// would have self-corrected to `1` within ~1.4 ms regardless of what
// `s1_db` started at. The initial-value story is refuted by this file's own
// arithmetic, independent of the (still open, needs the Gowin user guide)
// question of whether declared initial values are even honoured on this
// silicon. Confirmed instrumentally too: reverting to this exact original
// form and re-testing (kill Gowin processes, physical replug, arm `M0`,
// press S1) fired clean, same as it always has -- the toolchain was healthy,
// so the fix build's silence (including `M2`, which touches none of this)
// was a real regression, most likely from the reset's own added complexity
// (an async reset newly touching 20 registers, mixed preset/clear in one
// block, against `sys_rst_n` = `rst_cnt[17]`, an unsynchronised net, on a
// margin-`clk_sys` design).
//
// Live hypothesis, NOT measured, do not build on it until it is: the weak
// internal pull-up on this pin losing against switching noise during the
// ROM copy. Correlation: rounds 8b/9 (pre-`hold`) released the core every
// time; rounds 12-14 (post-`hold`, which lengthens the copy ~68%) never do.
// See the round-15 taps below, added to test this directly.
reg  [2:0] s1_sync = 3'b111;              // async pin -> clk_sys (+1 extra stage)
always @(posedge clk_sys) s1_sync <= {s1_sync[1:0], s1};
reg         s1_db  = 1'b1;                // debounced level, 1 = released
reg  [15:0] s1_cnt = 16'd0;
always @(posedge clk_sys) begin
    if (s1_sync[2] == s1_db) s1_cnt <= 16'd0;    // stable -> hold, clear timer
    else begin
        s1_cnt <= s1_cnt + 1'b1;                 // changed -> time how long
        if (&s1_cnt) s1_db <= s1_sync[2];        // stable long enough -> accept
    end
end
wire s1_core_rst = ~s1_db;                // pressed (low) => hold the core in reset
                                           // -- NO LONGER GATES reset_n, see below
wire s1_pressed  = ~s1_db;                // #32: same debounced level, reused as
                                           // the joypad's "Run" input -- see below

// #177: S1 = the companion's OSD button (sysctrl buttons[1]; FPGA-Companion
// sysctrl.c:288-295 -> menu.c menu_button_state: with a pad/keyboard present
// a press toggles the OSD like F12, without one it drives the menu alone:
// <200 ms next, >200 ms select, >3 s back). ACTIVE-HIGH (see the s1 port
// comment): pressed = s1_db = 1. buttons[0] is the companion's own
// hold-2-s MCU reset (sysctrl.c:277-285) and stays 0. s1_db powers up at 1
// for ~1.4 ms until the debounce settles to the released 0; sysctrl sees
// that as one change, the MCU reads 0 when it is up, and a 0 read opens
// nothing (menu_button_state acts on state&1 only).
wire osd_button = s1_db;

// **#75 FIX 2026-09-05: `s1_core_rst` dropped from `reset_n`.** Round 15
// proved it directly, not just by correlation: `g15_pin_low_during_copy`
// latched `1` -- the S1 pin genuinely reads low at some point during the ROM
// copy (the weak internal pull-up losing against switching noise, exactly
// the live hypothesis this tap was built to test). The debounce then
// correctly does its job on a bad input and latches "held", and nothing
// ever un-latches it because the noise recurs somewhere in the copy on
// every boot. This is a real signal-integrity problem on `s1`, not a logic
// bug in the debounce (round 15 also confirmed the debounce logic itself is
// sound: it takes 65536 consecutive clean cycles to change state, and that
// is exactly what it demands).
//
// `s1_core_rst` was a JTAG-debug convenience only -- warm-resetting the CPU
// with the analyzer cable attached, so a capture didn't need to survive a
// power-cycle (which drops this board's one JTAG/power USB-C link). It was
// never needed for the game to boot. Gating the COLD-BOOT release on a pin
// that provably glitches during the very phase that release depends on is
// the wrong trade -- it breaks every real boot to save a debug convenience.
// Dropped from `reset_n` entirely rather than reworking the debounce (a
// majority filter would fix the latch-forever failure mode but not the
// underlying noise, and reintroducing S1-driven resets is a separate,
// later ticket if the workflow need for it returns).
//
// The core stays in reset until the ROM is loaded AND VRAM is zeroed --
// unconditionally now, S1 no longer has a say in it.
// `reset_n` itself (= sys_rst_n & ~loading & ~vram_clearing) is now
// pce_reset_seq's own output (#112), declared above.
// #31 round 7: an OSD-picked game load (rom_sdc_loader_inst's own
// load_done, a genuine one-cycle pulse in the clk_sys domain -- that
// module's own port comment) needs to restart the CPU so it fetches from
// the JUST-OVERWRITTEN SDRAM content instead of continuing to execute
// whatever it had cached/was running from the OLD ROM. A single clk_sys
// cycle is not trusted as a real CPU reset on its own -- every OTHER
// reset in this design is held for a deliberate multi-millisecond pass
// (pce_reset_seq.v's own ~6-12ms VRAM-clear pace), never a single pulse --
// so this stretches load_done into an 18-bit counter's worth (2^18 clk_sys
// cycles =~ 6.07ms at 43.2MHz), matching that same established convention
// rather than trusting a marginal one-cycle pulse to reliably reset every
// piece of internal HuC6280/VDC state.
//
// Deliberately separate from `cold_reset`/COLD_RESET (unchanged, still
// `~reset_n`, still only a real power-on event) -- COLD_RESET's real job
// (per pce_top_extram.vhd's own header, battery-backed save RAM init) has
// nothing to do with picking a different game mid-session, and should not
// fire on every OSD reload.
reg [17:0] sdc_soft_reset_cnt    = 18'd0;
reg        sdc_soft_reset_active = 1'b0;
always @(posedge clk_sys) begin
    if (sdc_load_done) begin
        sdc_soft_reset_active <= 1'b1;
        sdc_soft_reset_cnt    <= 18'd0;
    end else if (sdc_soft_reset_active) begin
        if (&sdc_soft_reset_cnt) sdc_soft_reset_active <= 1'b0;
        else                     sdc_soft_reset_cnt    <= sdc_soft_reset_cnt + 1'b1;
    end
end
wire sdc_soft_reset = sdc_soft_reset_active;

// #154: no built-in game. rom_loader skips the flash copy (NO_BUILTIN_ROM,
// its SKIP_FLASH_COPY), so SDRAM holds nothing until the first OSD pick.
// Hold the CPU in reset until that first sdc_load_done, like MiSTer holding
// RESET through cart_download -- except MiSTer then runs whatever is in
// SDRAM (boot.rom), and we have none, so we keep holding. Screen stays
// black; F12 still works (the companion and SD loader are on sys_rst_n).
localparam NO_BUILTIN_ROM = 1'b1;

// #158: OSD Reset. The menu's Reset button runs the XML action R=1, 10 ms,
// R=0 (pcehero_menu.xml; confirmed in the decompressed pcehero_menu.hex).
// sysctrl latches it into companion_system_reset on clk_pixel. Same use as
// NanoMig (tang_nano20k_top.sv:181, osd_reset = system_reset[0] ORed into
// nanomig_reset as a level): bit 0 is set for reset(1) and coldboot(3).
// 2-FF sync into clk_sys; the 10 ms level is longer than the 6 ms
// sdc_soft_reset stretch, so no stretch is added. cold_reset is left alone,
// like sdc_soft_reset: this restarts the game, it is not a power-on.
// Declared here, not with the other companion_* nets, because a net used
// before its declaration becomes an implicit 1-bit wire in Gowin.
wire [1:0] companion_system_reset;   // driven by fpga_companion_inst
(* async_reg = "true" *) reg [1:0] osd_reset_sync = 2'b00;
always @(posedge clk_sys) osd_reset_sync <= {osd_reset_sync[0], companion_system_reset[0]};
wire osd_reset = osd_reset_sync[1];

// #174: OSD 'No game' then Reset unloads the game. 'No game' arrives as an
// INSERTED with size 0 (rom_sdc_loader's ejected pulse); it only arms
// cart_ejected, the running game is left alone. The next OSD Reset then
// clears cart_loaded: the CPU is held and the idle bars come back. A new
// load disarms it, so Reset without 'No game' still restarts the game.
// The ROM bytes stay in SDRAM; nothing reads them while cart_loaded is 0.
wire sdc_ejected;                    // driven by rom_sdc_loader_inst
reg cart_ejected = 1'b0;
always @(posedge clk_sys)
    if (sdc_load_done)    cart_ejected <= 1'b0;
    else if (sdc_ejected) cart_ejected <= 1'b1;
reg cart_loaded = 1'b0;
always @(posedge clk_sys)   // same sync, init-valued shape as sdc_soft_reset_*
    if (sdc_load_done)                  cart_loaded <= 1'b1;
    else if (osd_reset & cart_ejected)  cart_loaded <= 1'b0;
wire no_cart_hold = NO_BUILTIN_ROM & ~cart_loaded;

wire core_reset = ~reset_n | sdc_soft_reset | no_cart_hold | osd_reset;
wire cold_reset = ~reset_n;

// ---------------------------------------------------------------------------
// S2 -- #32's real-hardware joypad trial input, "I". Same sync+debounce
// shape as s1 above (2^16 clk_sys ~1.4 ms), a proven pattern on this exact
// pin family; s2_pressed is active-HIGH (1 = pressed), matching
// rtl/joypad.v's pad_* convention.
// #32, 2026-09-28: the S2 PIN is active-HIGH too, not active-low like the
// .cst comment assumed. Measured on jcapture (round32d_cpu.tcl): released ->
// s2_pressed=1 40/40, held -> 0 40/40. So Run read as permanently held, the
// game never saw a new Run press from USB Start, and "S2 works" was S2's
// RELEASE edge. Fixed here: pin level is the pressed level, idle 0.
reg  [2:0] s2_sync = 3'b000;
always @(posedge clk_sys) s2_sync <= {s2_sync[1:0], s2};
reg         s2_db  = 1'b0;                // debounced level, 1 = pressed
reg  [15:0] s2_cnt = 16'd0;
always @(posedge clk_sys) begin
    if (s2_sync[2] == s2_db) s2_cnt <= 16'd0;
    else begin
        s2_cnt <= s2_cnt + 1'b1;
        if (&s2_cnt) s2_db <= s2_sync[2];
    end
end
wire s2_pressed = s2_db;

// ---------------------------------------------------------------------------
wire o_rom_rd;
wire [21:0] o_rom_a;
wire o_rom_clken;
wire [10:0] o_brm_a;
wire [7:0] o_brm_di;
wire o_brm_we;
wire [15:0] o_vram0_a;
wire [15:0] o_vram0_do;
wire o_vram0_rd;
wire o_vram0_we;
wire [15:0] o_vram1_a;
wire [15:0] o_vram1_do;
wire o_vram1_rd;
wire o_vram1_we;
wire o_gg_avail;
wire [1:0] o_joy_out;
wire [21:0] o_ext_ram_a;
wire [7:0] o_ext_ram_do;
wire o_ext_ram_ce;
wire o_ext_ram_rd;
wire o_ext_ram_wr;
wire [16:0] o_adram_a;
wire [3:0] o_adram_di;
wire o_adram_we;
wire o_adram_rd;
wire [95:0] o_cd_comm;
wire o_cd_comm_send;
wire [79:0] o_cd_dout;
wire o_cd_dout_send;
wire o_cd_reset;
wire o_cd_data_end;
wire o_cd_fifo_halffull;
wire [15:0] o_cdda_sl;
wire [15:0] o_cdda_sr;
wire [15:0] o_adpcm_s;
wire [15:0] o_psg_sl;
wire [15:0] o_psg_sr;
wire [1:0] o_video_dcc;
wire [2:0] o_video_r;
wire [2:0] o_video_g;
wire [2:0] o_video_b;
wire o_video_bw;
wire o_video_ce;
wire o_video_ce_fs;
wire o_video_vs;
wire o_video_hs;
wire o_video_hbl;
wire o_video_vbl;

// VDC vblank-interrupt diagnostic. Declared here because the instantiation
// below references them; the LED mapping and the truth table they decide are
// documented at the led[] assignments.
//
// #31 round 6, 2026-09-23, CORRECTION: EVERY wire below (not just the three
// the earlier round-3/4 correction caught -- o_vdisp/o_cpuwr_pend/o_slot_cpu)
// has ZERO connection anywhere in the CURRENT pce_top instantiation
// (rtl/pce_top_extram.vhd's real entity port list, read end to end -- no
// VDC0_IRQ_N port, no ANY_REG_WR-class port, nothing beyond the five
// DBG_VDC_* ports, has existed here since the 2026-09-01 diagnostic-port
// removal). o_vdc_irq_n, o_ar, o_any_wr, o_ram_we, o_ram_sel, o_cr_ie_vc,
// o_irq_vbl, o_cr_ie_rc, o_irq_rcr, o_irq_any, o_vce_wr, o_vdc_wr are ALL
// permanently-undriven dangling wires. Every sticky latch reading them
// (any_wr_seen, ar_or, ar_nonzero_seen, ar2_seen, ram_sel_seen,
// cpuwr_pend_seen, vce_written, vdc_written, irq_vbl_s, ie_any_s,
// vdc_irq_seen, irq1_low_seen) has been latching a constant, synthesis-
// resolved value since before this ticket started -- rounds 2-5's own
// "any_wr_seen=0"/"vdc_irq_seen=1" readings prove nothing about real CPU
// write behaviour. Kept declared (so every existing latch below still
// elaborates unchanged, a correction not a rewrite) but no longer trusted --
// see w_dbg_cpu_wr below for the one real replacement built this round.
wire o_vdc_irq_n;
wire o_vce_wr, o_vdc_wr;
wire o_vram_write_raw, o_vram_a15;
wire o_vdisp, o_cpuwr_pend, o_slot_cpu;
wire o_cr_ie_vc, o_irq_vbl;
wire o_cr_ie_rc, o_irq_rcr, o_irq_any;
wire o_ram_we, o_ram_sel, o_any_wr;
wire [7:0] o_ram_do;
wire [4:0] o_ar;
wire [1:0] o_vdc_wr_a;
wire [7:0] o_cpu_do;

// #87 round-18 GAO taps -- CPU-side VDC0 register-write bus. Unlike the dead
// o_ar/o_vdc_wr/... wires above (zero drivers in this build, see the round-4
// PA2091 note near g_resetn), these ARE driven: the five DBG_VDC_* ports were
// added to pce_top_extram.vhd's entity and are connected in the instance below.
wire [4:0] w_dbg_vdc_ar;
wire [7:0] w_dbg_vdc_wdata;
wire       w_dbg_vdc_wstb;
wire [4:0] w_dbg_vdc_armax;
wire       w_dbg_vdc_initdone;

// #31 round 6: the one real fix for the dead o_any_wr/o_ar/o_ram_we/
// o_ram_sel/o_vdc_irq_n/o_vdisp family above -- a genuinely driven port,
// added to pce_top_extram.vhd the same way the five DBG_VDC_* ports were.
wire       w_dbg_cpu_wr;

// ---------------------------------------------------------------------------
// **#103: the CPU 8 KB work RAM, served from SDRAM.**
//
// WRAM_SDRAM = 0 (default): work RAM stays in the four on-chip blocks
// (pce_top_extram USE_INTERNAL_RAM = 1) and everything here is inert --
// EXT_RAM_SEL is constant 0, so wram's FSM never leaves idle: wram_active = 0,
// wram_rdy = 1, and the p2-port mux passes rom_loader straight through. The
// bitstream is unchanged.
//
// WRAM_SDRAM = 1: USE_INTERNAL_RAM = 0, the four blocks are freed (#100: that
// is what lets VRAM_BRAM = 1 close on this board), and rtl/wram_sdram.v serves
// the $F8-$FB zero-page/stack accesses off pce_sdram_ctrl's CPU port -- the
// write-capable sibling of rom_loader's read-only ROM client. wram_rdy is
// ANDed into ROM_RDY (-> HuC6280 WAIT_N) so a work-RAM access stalls the CPU
// exactly as a ROM cache miss does. Proven in sim: sim/tb_wram.v (real
// wram_sdram + real pce_sdram_ctrl + real sdram + rom_loader on the shared
// port) -- rd_checked=1426 rd_bad=0, rom_checked=137 rom_bad=0, rdy_bad=0.
//
// The two masters on the CPU port are serial, never concurrent: a work-RAM
// cycle has ROM_RD low (rom_loader idle in S_RUN), and a ROM cache miss stalls
// the CPU so no work-RAM cycle can start. `wram_active` is a static selector,
// not an arbiter. To ship it: set WRAM_SDRAM = 1 here and VRAM_BRAM = 1 below
// (@build LIVE TASK, docs/SDRAM_PORT.md). Declared here (not by the client
// instance further down) because the pce_top generic and EXT_RAM_DI need it,
// and Gowin rejects a localparam forward reference (ERROR EX3884).
//
// #104: set to 1 (with VRAM_BRAM = 1 below and clocks_slow above) to build the
// route-B "look" bitstream -- VRAM in block RAM at 42.1875 MHz. Revert to 0 to
// restore the functional baseline.
localparam WRAM_SDRAM = 1;

// #120 (2026-09-14): non-booting synthesis PROBE, Dennis's first-choice fix
// for the work-RAM slowdown (#111) -- can the CPU's 8 KB work RAM fit into
// block RAM too, the way VRAM_BRAM did (#100), instead of bank-interleaving
// the SDRAM controller (#112, the fallback if this doesn't fit)? Set to 1 for
// the probe build only: @build reports BSRAM count and clk_sys Fmax / Setup
// TNS with rtl/wram_bram.vhd in the design. NOT the real client -- see that
// file's header. Default 0 ships bit-identical to before this ticket.
//
// #116, 2026-09-20: re-probed now that entity-scoped syn_romstyle on the
// HuC6280 microcode tables freed 6 BSRAM blocks (46/46 -> 40/46, confirmed
// real at the per-module level, docs/captures/bsram_116.md). #120's original
// answer ("no headroom") was BSRAM-limited, not timing-limited -- its own
// measured cost was LUT +5912/register +2408 with every clock closing clean.
// PARTS_CATALOGUE.md separately states the 8KB work RAM is worth 4 blocks.
// Back to 1 for #130 (2026-09-22): the two blockers are now decoupled.
// #129 already cleared wram_bram.vhd's own logic (ext_ram_ce never even
// asserted across a full 30 real seconds). This session's own #130 capture
// then proved #121's DQ Setup violation causes real, reproducible ROM-read
// corruption specifically at clk_ram=129.6 MHz -- and ROM shares this exact
// SDRAM bus regardless of WRAM_BRAM, so #128's original 3/3 black-screen
// trial (run at 129.6 MHz) can't be blamed on wram_bram.vhd fairly. clk_ram
// is reverted to 86.4 MHz in the same commit (rtl/clocks_slow.v) -- the rate
// the known-good 0x0EBA/0x7891 boots already proved safe -- so this build
// tests wram_bram.vhd on its own, without #121's clock-raise-only failure
// mode in the way. JCAPTURE also off this build (see that localparam) --
// this is a plain hardware boot trial, not a diagnostic capture.
localparam WRAM_BRAM = 1;

// #112: bank-interleaved SDRAM engine build-time knob. 0 (default): ships
// bit-identical to before this ticket -- pce_sdram_ctrl.v (`memory`, below)
// is unchanged and alone drives the physical SDRAM pins; pce_sdram_bank2.v
// is not instantiated at all (fully excluded by the generate guard below,
// the same "must not exist in the off state" guarantee WRAM_BRAM's own
// probe gives -- @build's synthesis-neutral check for this side of the
// commit is docs/SDRAM_PORT.md top). 1: pce_sdram_bank2.v + a dedicated
// pce_sdram_bank2_client.v adapter per client (ROM, WRAM) replace
// pce_sdram_ctrl.v as the thing that actually talks to the chip -- ROM and
// WRAM each get an exclusive bank instead of queueing behind one another on
// pce_sdram_ctrl's single shared CPU/ROM port, which is this whole ticket's
// point (docs/captures/bank_interleave_spec.md). `memory` (pce_sdram_ctrl)
// stays instantiated either way -- every GAO/debug tap below (`mem_cstate`,
// `mem_sync`, `memory.ram.ram_din`, ...) references it by name and would
// fail to elaborate if it vanished -- but at SDRAM_BANK2=1 its CPU-port
// request (`ram_req`) and chipset-port write (`vram_write`) are both forced
// to 0 below and its physical command/address pins are rerouted to
// disconnected local nets, so it can never issue a real command and,
// critically, can never assert its own DQ driver -- the one signal still
// wired straight to the real pin either way (`bank2`'s own tri-state driver
// is the only one that can ever actually drive it once that holds).
// Flipped to 1 (2026-09-16, @design): SDRAM_BANK2=0 already confirmed
// zero-cost on real synthesis (docs/BUILD_NOTES.md 2026-09-16, bb814e9) --
// this is the next single variable, a report-only build to get real Fmax/TNS
// for the engine actually live. Not yet flashed -- docs/SDRAM_PORT.md #112
// top has the LIVE TASK.
localparam SDRAM_BANK2 = 1;

wire        wram_active, wram_rdy;
wire        wram_cpu_ce;              // #103: HuC6280 CPU_CE from the pce instance
wire [22:0] wc_ram_addr;
wire [7:0]  wc_ram_din;
wire        wc_ram_req, wc_ram_write;
wire [7:0]  wram_ext_di;
wire [7:0]  wram_sdram_ext_di;     // #120: wram_sdram's own ext_di, pre-mux
wire [7:0]  wram_bram_dout;        // #120: the wram_bram probe's output
wire        wram_bram_rdy = 1'b1;  // #120: sim-proven no stall needed -- see wram_bram.vhd

// #120: which client drives EXT_RAM_DI / the CPU stall / the p2 SDRAM port.
// WRAM_BRAM=0 (default): wram_sdram unchanged, byte for byte. WRAM_BRAM=1:
// the block-RAM probe's output feeds the CPU instead, and the SDRAM p2 port
// is freed back to rom_loader (the block-RAM path never touches it).
wire        wram_active_eff = WRAM_BRAM ? 1'b0          : wram_active;
wire        wram_rdy_eff    = WRAM_BRAM ? wram_bram_rdy : wram_rdy;
assign      wram_ext_di     = WRAM_BRAM ? wram_bram_dout : wram_sdram_ext_di;

wire        rom_rdy_ldr;
// rom_loader.v's own plain CPU-fetch/prefetch output -- NOT arbitrated with
// SD writes at all, as of #31 round 22. History: round 7's external mux
// (ISOLATE_SD_FROM_ROM_BUS/sdc_owns_bus) cost a real ~5 MHz clk_sys Fmax
// (round 20) sitting between two already-existing flops; round 21 moved
// that same arbitration INSIDE rom_loader.v's own case-statement-driven
// registers instead (S_SDCWRITE/S_SDCWRITE2, since removed) -- better
// timing margin, but it corrupted real hardware anyway (flash-boot itself
// broke, not just the SD-reload path -- docs/RESUME_HERE.md's own round 21
// entry). Round 22 diffed two real working cores (Torlus's FPGAPCE,
// Alastair Robinson's sdram_amr.sv) and found the actual shape error: never
// mux this signal group client-side AT ALL, no matter where the mux sits --
// give the SD write-catcher its OWN dedicated port straight into
// pce_sdram_bank2.v (sdcw_*, see that module's own port comment) and let
// the SDRAM engine's own per-bank request latch arbitrate it in hardware,
// the same shape #112 already uses for ROM vs WRAM. rom_loader.v is back to
// knowing nothing about SD writes.
wire [22:0] ldr_ram_addr;
wire [7:0]  ldr_ram_din;
wire        ldr_ram_req, ldr_ram_write;
wire        ldr_ram_wword;
wire [15:0] ldr_ram_din16;

// rom_sdc_loader_inst's own want/ack handshake -- now consumed by
// sdc_write_bridge_inst (this file's own sdcw_ram_addr comment, further
// down), not rom_loader_inst.
wire        sdc_want_write;
wire [22:0] sdc_write_addr;
wire [7:0]  sdc_write_din;
wire        sdc_write_ack;

// The muxed CPU/ROM port that feeds pce_sdram_ctrl. Names kept so the `memory`
// instance and every debug tap downstream are unchanged. #112: at
// SDRAM_BANK2=1 `ram_req` is forced 0 -- see that localparam's own comment --
// so `memory` never sees a CPU-port request at all; ROM and WRAM instead go
// straight to their own pce_sdram_bank2_client.v adapter, below.
wire [22:0] ram_addr   = wram_active_eff ? wc_ram_addr  : ldr_ram_addr;
wire [7:0]  ram_din    = wram_active_eff ? wc_ram_din   : ldr_ram_din;
wire        ram_req    = SDRAM_BANK2 ? 1'b0 : (wram_active_eff ? wc_ram_req : ldr_ram_req);
wire        ram_write  = wram_active_eff ? wc_ram_write : ldr_ram_write;
wire        ram_wword  = wram_active_eff ? 1'b0 : ldr_ram_wword;   // wram byte-masks
wire [15:0] ram_din16  = ldr_ram_din16;
// ROM_RDY -> HuC6280 WAIT_N: low while EITHER master has an access outstanding.
wire        rom_rdy    = rom_rdy_ldr & wram_rdy_eff;
// #150: declared HERE, ahead of the pce_top instance that consumes it. The
// first #165 build declared it after that instance: Gowin made an implicit
// 1-bit net at the port ("Undeclared symbol 'rom_do_pce'", EX3638,
// "Net 'rom_do_pce[7]' does not have a driver") and no game booted.
// Driven next to rom_do's own declaration below.
wire [7:0]  rom_do_pce;

// #112 (SDRAM_BANK2=1 only, dead wiring at 0): each client's own dedicated,
// unmuxed path to pce_sdram_bank2.v via its own adapter -- no shared port,
// unlike pce_sdram_ctrl's CPU/ROM port above. That mux (`wram_active_eff`)
// IS the queueing this ticket exists to remove; ROM and WRAM each get an
// uncontended path start to finish, exactly as sim/tb_wram_bank2.v already
// proved (docs/SDRAM_PORT.md 2026-09-16: rd_checked=3597 rd_bad=0
// rom_checked=628 rom_bad=0 rdy_bad=0, identical to the old engine's own
// counts). Declared here, driven by the generate block further down
// (either the real adapter/engine instances at SDRAM_BANK2=1, or plain 0/
// idle defaults at 0 -- same idiom WRAM_BRAM's own probe output uses).
wire [7:0]  rom_b2_dout;
wire [31:0] rom_b2_dout_w;
wire [31:0] rom_b2_dout_w2;  // #wideline: the burst's second word
wire        rom_b2_busy;
wire [18:0] rom_b2_addr;
wire [31:0] rom_b2_din, rom_b2_dout32, rom_b2_dout32_2;  // #wideline
wire [3:0]  rom_b2_dqm;
wire        rom_b2_req, rom_b2_we, rom_b2_ack;

wire [7:0]  wram_b2_dout;
wire        wram_b2_busy;
wire [18:0] wram_b2_addr;
wire [31:0] wram_b2_din, wram_b2_dout32;
wire [3:0]  wram_b2_dqm;
wire        wram_b2_req, wram_b2_we, wram_b2_ack;

// #31 round 22: the SD write-catcher's own dedicated path -- sdc_write_bridge
// (below) converts rom_sdc_loader_inst's want/ack contract into the plain
// req/busy contract every other client of pce_sdram_bank2_client already
// speaks; a THIRD pce_sdram_bank2_client instance (g_sdram_bank2, below)
// adapts that onto pce_sdram_bank2.v's own dedicated sdcw_* port (bank 0's
// second client -- see that module's own port-block comment). No mux
// anywhere in this chain; the client is uncontended start to finish, same
// shape rom_b2_*/wram_b2_* already are for their own clients.
wire [22:0] sdcw_ram_addr;
wire [7:0]  sdcw_ram_din;
wire        sdcw_ram_req;
wire        sdcw_ram_busy;

wire [18:0] sdcw_b2_addr;
wire [31:0] sdcw_b2_din;
wire [3:0]  sdcw_b2_dqm;
wire        sdcw_b2_req, sdcw_b2_ack;

wire        bank2_ready;
wire [10:0] bank2_sd_addr;
wire [3:0]  bank2_sd_dqm;
wire [1:0]  bank2_sd_ba;
wire        bank2_sd_cke, bank2_sd_cs, bank2_sd_we, bank2_sd_ras, bank2_sd_cas;

// #130: pce_sdram_bank2's clk_ram-domain debug taps -- see the jcapture_probe
// instantiation below, which this build's capture bus is built from.
wire [31:0] b2_dbg_sd_data_q;
wire [1:0]  b2_dbg_latch2_port;
wire [18:0] b2_dbg_latch2_addr;
wire [3:0]  b2_dbg_write_recent;

// #112: pce_sdram_ctrl's own physical-pin outputs, rerouted to local nets
// instead of the bare top-level ports so the final mux (after its
// instantiation, below) can decide whether they -- or pce_sdram_bank2's --
// actually reach the chip. IO_sdram_dq is the one exception, wired straight
// through in both directions; see SDRAM_BANK2's own comment for why that's
// safe.
wire        ctrl_O_sdram_clk, ctrl_O_sdram_cke, ctrl_O_sdram_cs_n;
wire        ctrl_O_sdram_cas_n, ctrl_O_sdram_ras_n, ctrl_O_sdram_wen_n;
wire [10:0] ctrl_O_sdram_addr;
wire [1:0]  ctrl_O_sdram_ba;
wire [3:0]  ctrl_O_sdram_dqm;
wire        ctrl_mem_ready;

// #32: the PC Engine joypad protocol (rtl/joypad.v, diffed against two
// working originals -- see its own header). o_joy_out is `pce`'s own
// JOY_OUT[1:0] below; both bits consumed since #153 (SEL + CLR, MiSTer multitap).
// pad_run also includes s2_pressed (see the S2 port comment above for why
// S1 is permanently out of this). D-pad/I/II now come from the real companion pad
// (FPGA-Companion, vendored unmodified in source/fpga_companion/ from
// MSXnano-MiSTle/CoreSwitch's own already-working copy -- not written from
// scratch). Its `joystick0[7:0]` byte's low 6 bits are a settled, multiply-
// confirmed convention (MSXHeroTN's own real, working top.v: bit0=Right,
// 1=Left, 2=Down, 3=Up, 4=Fire1, 5=Fire2) -- ported directly, not guessed.
// pad_select/pad_run, 2026-09-27: joystick0_console's bit layout is no
// longer undocumented -- read the actual upstream firmware source (rung 1,
// not a capture guess), MiSTle-Dev/FPGA-Companion src/hid.c,
// parse_with_sdl_mapping(): btn_extra bit0=leftshoulder(L), bit1=
// rightshoulder(R), bit2=back(Select), bit3=start(Run) -- the SDL
// GameControllerDB convention this whole firmware is built on. Wired
// directly: pad_select <= joystick0_console[2], pad_run <= s2_pressed |
// joystick0_console[3] (s2 kept as an OR, not replaced -- it's the one
// already-proven-working Run source this ticket has real hardware evidence
// for, per the design-call rule of not dropping a working path while adding
// an unproven one).
//
// D-pad RESOLVED, 2026-09-27 -- real upstream bug, not ours: Dennis found
// a community report
// where the same symptom is reported -- gamepad detected,
// action buttons work, directions dead -- and names a real fix in hid.c
// (an axis-parse overwrite bug) plus a second fix making the SDL
// database's own dpad mappings actually get used. The tagged v1.4.27/
// v1.4.29 releases either predate the fix or (per Dennis's own build-vs-
// release call) weren't confirmed to carry it cleanly; a fresh build from
// upstream `main` on the Mac is what actually fixed it on real hardware.
//
// THE "ONE-BIT ROTATION" WAS AN ARTIFACT OF THE MEASUREMENT. Retracted
// 2026-09-28. Two earlier wirings here -- 3bf5756's Left/Down swap and
// 716db2a's rotation -- were both wrong, and both came from readings that
// could not say WHICH button was down except by the clock.
//
// 716db2a's capture (tools/jcapture/round32_pad.tcl) correlated presses to
// samples purely by elapsed time: 140 untriggered samples 250ms apart while
// six buttons were pressed in an agreed order, ~3s held with ~2s gaps. It
// never observed Right at all -- Right was assigned "by elimination". A
// single press-interval of drift between operator and script produces
// exactly a one-position rotation of the labels, which is what it reported.
//
// Settled instead by reading the pad's OWN USB HID reports on the Mac,
// 2026-09-28, with the controller plugged into the host and no board in the
// loop (capture kept at docs/captures/pad_usb_hid_2026-09-28.md). Axis
// values are self-describing -- X=0x00 is left whatever the clock says --
// so this needs no correlation between a human and a sample index, which is
// precisely the weakness of the reading it replaces:
//
//   LEFT  -> X=0x00    RIGHT -> X=0xff    UP -> Y=0x00    DOWN -> Y=0xff
//
// Run through hid.c's own thresholds (AX_LOW 0x40 / AX_HIGH 0xC0) and its
// DIR_* defines (RIGHT 0x01, LEFT 0x02, DOWN 0x04, UP 0x08, applied at
// `joy |= dpad` with no remap after it), the firmware emits the ORIGINAL
// convention for this pad: bit0=Right, bit1=Left, bit2=Down, bit3=Up --
// the same one MSXHeroTN uses, and the same one hid.v copies through
// unaltered (`joystick0 <= data_in`). The pad is ordinary: a clean 2-axis,
// 10-button device whose map row (usb_controller_maps.h:634) decodes
// correctly field by field. There is no pad-specific quirk and no per-pad
// quirk table is needed.
//
// So the wiring below is the plain convention, and it is pad-INDEPENDENT:
// while this file deviated from it, every correctly-mapped controller was
// wrong, not just this one. That is the thing to check first if directions
// are ever reported wrong again -- and check it by reading the device on the
// host, which costs a minute and no build, BEFORE touching this file.
//
// (The upstream defect where hid.c never reads the map's *_mode fields is
// real -- zero occurrences in the file -- but it is NOT a factor here: for
// this row the hardcoded thresholds and the table agree exactly.)
//
// Run/Select: the SAME capture caught joystick0_console[2]/[3] firing
// cleanly on Select/Run, exactly matching this file's own existing wiring
// below -- no RTL change needed. The earlier "doesn't work" report was
// against the pre-fix firmware (v1.4.27); worth Dennis re-trying both in
// actual gameplay now that a working build is flashed.
wire [3:0] joypad_joy_in;
wire       pad_run_w;   // #32: named so jcapture reads the very net joypad gets
// #32, 2026-09-23: Dennis's real DB9 stick, not the ported reference,
// is the ground truth here -- "right stick is going down and down is going
// right." MSXnano-MiSTle's own decode (Up=db9[2]/Down=db9[1]/Left=db9[4]/
// Right=db9[3], its own joy0_msx logic) had Right and Down swapped on THIS
// shield's actual wiring; up/left were not reported wrong, left as ported.
// When a written source and Dennis disagree, the written source is the
// suspect (docs/PLAN.md's own standing rule) -- db9[1]/db9[3] swapped below
// to match what he's actually seeing, not the reference.
// SUPERSEDED 2026-09-28: the swap was real but in the wrong layer --
// rtl/joypad.v had Right/Down reversed vs the BIOS manual's EX_JOYSNS order
// (copied from Torlus), and the USB pad showed the identical swap. Fixed
// there; db9 restored to MSXnano-MiSTle's decode, so the DB9 stick's net
// mapping is unchanged by this pair of edits.
//
// pad_i (Fire1/db9[0]) reported not working -- not yet re-diagnosed; ask
// for a fresh read after this swap before changing it, since a rotational
// mislabeling elsewhere could also explain "does nothing" rather than "does
// something else".
//
// pad_ii's keyboard fallback (companion_keyboard[16], USB HID 'M') REVERTED
// 2026-09-23, same session: the very next flash after adding it was a black
// screen, game not booting at all -- a real regression, and a shape this
// project has hit before and already has a name for (#125/#112/#128,
// RESUME_HERE.md item 1): a change with no logical connection to the boot
// path still shifts real PLACEMENT enough to break an already-marginal,
// pre-existing timing margin elsewhere (the standing #121 IO_sdram_dq
// risk), even when the crude worst-slack NUMBER checked afterward looks
// unremarkable. `companion_keyboard` had no fanout anywhere before this --
// consuming even one bit of it forces the whole 128-bit keyboard decoder in
// source/fpga_companion/hid.v (previously fully dead-code-eliminated) to
// actually synthesize and place for the first time, a much bigger physical
// disruption than the direction swap above. Reverted to isolate it per the
// one-variable-at-a-time rule (RESUME_HERE.md's own audio-bug precedent) --
// confirm the boot regression is really gone before trying the M-key
// feature again, more carefully (a narrower slice of `keyboard`, not the
// full 128 bits, is the likely next attempt).
//
// DIAGNOSTIC ATTEMPT REVERTED, 2026-09-23: wiring db9[0] into pad_ii as well
// (to test I-vs-II blind) ALSO black-screened the boot, same as the M-key
// attempt above, even though this change added no new dead logic (db9[0]
// already had full fanout via pad_i) -- unlike that one, this doesn't fit
// "reviving a large dead subsystem shifts placement" as an explanation.
// Real, more worrying reading: clk_sys's own margin has been shrinking with
// every addition this session (see the build-by-build numbers in
// docs/PLAN.md #32's notes) and is now thin enough that even a single extra
// OR-gate input can be the straw that tips the standing #121 IO_sdram_dq
// risk into actually corrupting a real boot -- not a defect in this specific
// change, a symptom of how little margin is left on THIS build shape.
// Reverted rather than pushed further -- further pad_* wiring changes on
// this exact build should be treated as real risk, not routine, until
// margin is recovered or the #121 risk itself is addressed (both bigger,
// separate jobs, not something to improvise mid-diagnosis).
//
// #153, 2026-09-29: multitap (TurboTap) ported from MiSTer TurboGrafx16.sv
// into rtl/joypad.v -- now clocked, consumes CLR (o_joy_out[1]) too. P1 =
// the same inputs as before; P2 = the companion's second USB pad
// (joystick1, same bit layout as joystick0) plus its Select/Run
// (joystick1_console, newly decoded in hid.v the same way as device 0's).
// p = {run, select, ii, i, left, down, right, up}.
//
// #159: turbo, MiSTer's Controller = "2 Turbo" (see rtl/joypad.v). Turbo
// buttons {VI, V, IV, III} = {R shoulder, L shoulder, pad button 4, pad
// button 3}: joystick[7:6] are buttons 3/4 (MSXnano-MiSTle top.v already
// uses them as its turbo buttons on this same companion firmware), and
// joystick_console[1:0] are R/L (hid.c btn_extra). The OSD list writes the
// companion's existing "F" value (sys_ctrl.v system_autofire): 0 = 2
// Buttons, 1 = 2 Turbo. Must be 0,1 -- the firmware steps a list by
// position (menu.c:1030), so 1/2 showed a blank entry on #175.
// Quasi-static level from clk_pixel, 2-FF synced like osd_reset. Declared
// here, ahead of the joypad port that uses it (no forward use in Gowin).
wire [1:0] companion_system_autofire;   // driven by fpga_companion_inst
(* async_reg = "true" *) reg [1:0] pad_turbo_sync = 2'b00;
always @(posedge clk_sys) pad_turbo_sync <= {pad_turbo_sync[0], companion_system_autofire == 2'd1};
wire pad_turbo_en = pad_turbo_sync[1];

// #217: the USB pad bits come from fpga_companion_inst on clk_pixel; joypad_inst
// registers them on clk_sys. The SDC groups the two clocks async, so this was
// the one unsynchronised clk_pixel -> clk_sys crossing into core state (joy_in
// is read by the CPU). The references have no crossing here at all (NanoMig and
// MiSTeryNano run the companion on the core clock; MiSTer's hps_io joystick is
// on clk_sys). Each bit is an independent button, so a per-bit 2-FF is enough:
// a sample torn across bits is just two presses landing one scan apart.
// Audit table: docs/CDC_AUDIT.md.
wire [7:0]   joystick0, joystick0_console;   // driven by fpga_companion_inst
wire [7:0]   joystick1, joystick1_console;   // #153: P2
(* async_reg = "true" *) reg [31:0] pad_sync1 = 32'd0;
(* async_reg = "true" *) reg [31:0] pad_sync2 = 32'd0;
always @(posedge clk_sys) begin
    pad_sync1 <= {joystick1_console, joystick1, joystick0_console, joystick0};
    pad_sync2 <= pad_sync1;
end
wire [7:0] joy0_s  = pad_sync2[7:0];
wire [7:0] con0_s  = pad_sync2[15:8];
wire [7:0] joy1_s  = pad_sync2[23:16];
wire [7:0] con1_s  = pad_sync2[31:24];
assign pad_run_w = s2_pressed | con0_s[3];

joypad #(.MULTITAP(1)) joypad_inst (
    .clk         (clk_sys),
    .joy_out_sel (o_joy_out[0]),
    .joy_out_clr (o_joy_out[1]),
    .p1_turbo    ({con0_s[1], con0_s[0], joy0_s[7], joy0_s[6]}),
    .p2_turbo    ({con1_s[1], con1_s[0], joy1_s[7], joy1_s[6]}),
    .turbo_en    (pad_turbo_en),
    .p1          ({pad_run_w,          con0_s[2],
                   joy0_s[5] | ~db9[5], joy0_s[4] | ~db9[0],
                   joy0_s[1] | ~db9[4], joy0_s[2] | ~db9[1],
                   joy0_s[0] | ~db9[3], joy0_s[3] | ~db9[2]}),
    .p2          ({con1_s[3], con1_s[2],
                   joy1_s[5], joy1_s[4],
                   joy1_s[1], joy1_s[2],
                   joy1_s[0], joy1_s[3]}),
    .joy_in      (joypad_joy_in)
);

// #32: the companion link itself -- USB HID -> joystick0/keyboard, over SPI
// to whichever MCU answers (on-board BL616 or an external MiSTeryShield20k
// RP2040, Dennis's call, see the port comment above; identical wiring
// either way). `reset` uses `~pll_locked`, same reasoning as MSXHeroTN's
// own comment on this exact port: the companion link and its config
// should survive a core reset, not be torn down by one.
//
// `.clk` CHANGED 2026-09-23, real cause of the garbled OSD content found
// by checking a THIRD real reference, not by guessing further: this was
// `clk_sys` (~50 MHz), while `osd_u8g2_inst` below runs on `clk_pixel`
// (28.8 MHz) -- companion_osd_strobe/start/data cross clock domains
// unsynchronised into a module that was never written expecting that.
// NanoMig's own real, working instantiation (src/tang/nano20k/top.sv,
// fetched and read, not assumed) puts its own companion (`mcu_spi`) AND
// `osd_u8g2` on the exact SAME clock, `clk_28m` -- no exception, no
// synchroniser, because there's no domain crossing to synchronise at all.
// That rate is almost exactly this project's own `clk_pixel` (28.8 MHz vs
// their 28 MHz) -- changed `.clk` here to `clk_pixel` to match that proven
// shape exactly rather than inventing a different fix. `mcu_spi_new.v`'s
// own comment ("if the reading side runs at 32 Mhz, this will work up to
// 64 MHz SPI clock") only needs the local clock fast enough relative to
// the real (modest, software-paced) Pico SPI rate -- 28.8 MHz keeps
// comfortable headroom for that, this isn't cutting it close.
wire [127:0] companion_keyboard;
// joystick0/1 + _console: declared above joypad_inst (#217, 2-FF synced there)
wire         companion_osd_strobe, companion_osd_start;
wire [7:0]   companion_osd_data;
// companion_system_reset: declared above osd_reset_sync (#158, no forward use)
wire         companion_system_turbo, companion_system_turbo_boot;
wire         companion_system_scanlines, companion_system_wide_screen;
wire         companion_system_stereo, companion_system_second_scc;
wire [2:0]   companion_system_volume;
wire         companion_system_pal;
wire [1:0]   companion_system_keyboard;
wire         companion_system_db9_port;
// companion_system_autofire: declared above joypad_inst (#159, no forward use)
wire         companion_system_save;

// #30: SDC target (3), core-initiated INSERTED/DIRECT -- clk_pixel domain,
// same as fpga_companion_inst itself (no crossing introduced here). Not yet
// consumed: rtl/rom_sdc_loader.v (clk_sys domain, still to be written) will
// need its own real synchronizer to cross these into the SD-reading state
// machine, the same discipline #32's CDC bug taught the hard way -- do not
// wire these into a clk_sys consumer without one.
wire        companion_sdc_inserted_strobe;
wire [7:0]  companion_sdc_inserted_drive;
wire [31:0] companion_sdc_inserted_size;
wire        companion_sdc_direct_strobe;
wire [7:0]  companion_sdc_direct_drive;
wire [31:0] companion_sdc_direct_start_sector;

// #31: SDC target (3), MCU-initiated STATUS/MCU_READ -- also clk_pixel
// domain, same reasoning as above. Now consumed: rom_sdc_loader_inst below
// owns the real clk_pixel <-> clk_sys crossing (both directions this
// time), see that module's own header.
wire        companion_sdc_mcu_read_req_toggle;
wire [31:0] companion_sdc_mcu_read_sector;
wire        companion_sdc_mcu_read_ready_toggle;
wire [8:0]  companion_sdc_mcu_buf_addr;
wire [7:0]  companion_sdc_mcu_buf_dout;

// #31: card_ready/card_type crossed clk_sys -> clk_pixel with a plain
// 2-flop resync -- both are quasi-static (set once during the card's own
// power-on init, held afterward), the textbook case that doesn't need the
// toggle-and-edge-detect technique the request/ready pulses above use.
// Driven from rom_sdc_loader_inst below (declared here, ahead of that
// instantiation -- Verilog elaboration doesn't require textual order for
// module-level wires). sdc_card_type is that same instance's own existing
// sd_card_type output, declared further down alongside its sibling
// diagnostic wires -- reused here, not redeclared.
wire       sdc_card_ready_w;
reg sdc_card_ready_sync1 = 1'b0, sdc_card_ready_sync2 = 1'b0;
reg [1:0] sdc_card_type_sync1 = 2'b00, sdc_card_type_sync2 = 2'b00;
always @(posedge clk_pixel) begin
    sdc_card_ready_sync1 <= sdc_card_ready_w;
    sdc_card_ready_sync2 <= sdc_card_ready_sync1;
    sdc_card_type_sync1  <= sdc_card_type;
    sdc_card_type_sync2  <= sdc_card_type_sync1;
end

// #31 round 8: CORE_RW's own clk_sys -> clk_pixel crossings -- want/
// lsector/local_busy are all quasi-static levels under rom_sdc_loader_inst's
// own S_RW_REQ/S_REQ hold (want stays asserted for the whole round trip,
// not a single-cycle pulse), same plain 2-flop resync as card_ready/
// card_type above, not a new pattern. The other direction (reply_toggle/
// reply_psector, fpga_companion_inst -> rom_sdc_loader_inst) needs no
// resync register here at all -- rom_sdc_loader.v already does its own
// toggle resync + edge-detect internally, the exact same way it already
// does for direct_strobe/inserted_strobe.
wire        sdc_core_rw_want_w;
wire [31:0] sdc_core_rw_lsector_w;
wire        sdc_core_rw_local_busy_w;
reg         sdc_core_rw_want_sync1 = 1'b0, sdc_core_rw_want_sync2 = 1'b0;
reg  [31:0] sdc_core_rw_lsector_sync1 = 32'd0, sdc_core_rw_lsector_sync2 = 32'd0;
reg         sdc_core_rw_local_busy_sync1 = 1'b0, sdc_core_rw_local_busy_sync2 = 1'b0;
always @(posedge clk_pixel) begin
    sdc_core_rw_want_sync1       <= sdc_core_rw_want_w;
    sdc_core_rw_want_sync2       <= sdc_core_rw_want_sync1;
    sdc_core_rw_lsector_sync1    <= sdc_core_rw_lsector_w;
    sdc_core_rw_lsector_sync2    <= sdc_core_rw_lsector_sync1;
    sdc_core_rw_local_busy_sync1 <= sdc_core_rw_local_busy_w;
    sdc_core_rw_local_busy_sync2 <= sdc_core_rw_local_busy_sync1;
end

// #31 round 10: the real fix for round 9's own "safe MCU trigger" follow-
// up task -- the SDC interrupt (int_in bit 3) must NOT fire the instant
// core_rw_want asserts. That instant is also the instant the companion
// firmware's own sdc_image_open() is still mid-way through sending the
// SAME INSERTED command that made core_rw_want assert in the first place
// -- round 8's real, hardware-confirmed crash. The STATUS response's own
// request bit (fed from the UNDELAYED sdc_core_rw_want_sync2 above) does
// not need this -- it is passive data the MCU only reads when it happens
// to poll, never something that pushes into the MCU's own call stack.
// Only the INTERRUPT (the thing that proactively wakes the MCU) needs the
// delay. clk_sys domain, matching where core_rw_want itself originates
// (rtl/rom_sdc_loader.v) -- resynced into clk_pixel the same simple level
// way immediately below, not a new pattern. 18-bit counter, ~6.07ms at
// 43.2MHz -- the SAME generous, multi-millisecond convention this file's
// own sdc_soft_reset (round 7) already established for "how long is
// enough to trust a real MCU/CPU operation has settled", not a fresh
// guess. Far longer than a single SPI command transmission could
// plausibly take, and imperceptible against the real, multi-second
// round trip a full SD-card sector read+CORE_RW handshake already costs
// the user regardless.
reg [17:0] sdc_core_rw_irq_delay_cnt = 18'd0;
reg        sdc_core_rw_irq_w = 1'b0;
always @(posedge clk_sys) begin
    if (!sdc_core_rw_want_w) begin
        sdc_core_rw_irq_delay_cnt <= 18'd0;
        sdc_core_rw_irq_w         <= 1'b0;
    end else if (&sdc_core_rw_irq_delay_cnt) begin
        sdc_core_rw_irq_w <= 1'b1;
    end else begin
        sdc_core_rw_irq_delay_cnt <= sdc_core_rw_irq_delay_cnt + 1'b1;
    end
end

reg sdc_core_rw_irq_sync1 = 1'b0, sdc_core_rw_irq_sync2 = 1'b0;
always @(posedge clk_pixel) begin
    sdc_core_rw_irq_sync1 <= sdc_core_rw_irq_w;
    sdc_core_rw_irq_sync2 <= sdc_core_rw_irq_sync1;
end

// #31 round 10: real hardware report -- the OSD crashes on selecting a
// game and never comes back, even ~7s later, well past both the ~6ms
// interrupt delay and the firmware's own 1s CORE_RW busy-poll timeout
// (src/sdc.c's SDC_CORE_RW_TIMEOUT_MS) -- a permanent fault, not a
// transient hang the firmware recovers from on its own. Four sticky bits,
// clk_sys domain (matching where all four source signals already live),
// answering exactly how far the real handshake got before whatever
// crashes it: did the sequencer even start (inserted_pulse decoded), did
// the (now genuinely delayed) interrupt ever actually reach the point of
// asserting, did a CORE_RW reply ever come back from the MCU (inferred
// from core_rw_want's own falling edge -- that transition only happens
// inside rom_sdc_loader.v's own S_RW_REQ on core_rw_reply_pulse, the
// exact event this needs, without adding a new port to expose the
// internal signal directly), and did load_done ever fire regardless
// (the whole transfer completing structurally even when the bytes never
// reached SDRAM -- true of round 9-20's ISOLATE_SD_FROM_ROM_BUS bypass,
// removed round 21).
reg sdc_core_rw_want_ever_seen  = 1'b0;
reg sdc_core_rw_irq_ever_seen   = 1'b0;
reg sdc_core_rw_reply_ever_seen = 1'b0;
reg sdc_load_done_ever_seen     = 1'b0;
reg sdc_core_rw_want_d = 1'b0;
always @(posedge clk_sys) begin
    sdc_core_rw_want_d <= sdc_core_rw_want_w;
    if (sdc_core_rw_want_w)                            sdc_core_rw_want_ever_seen  <= 1'b1;
    if (sdc_core_rw_irq_w)                             sdc_core_rw_irq_ever_seen   <= 1'b1;
    if (sdc_core_rw_want_d && !sdc_core_rw_want_w)      sdc_core_rw_reply_ever_seen <= 1'b1;
    if (sdc_load_done)                                  sdc_load_done_ever_seen     <= 1'b1;
end

wire        companion_sdc_core_rw_reply_toggle;
wire [31:0] companion_sdc_core_rw_reply_psector;

// #189: the two FPGA -> on-board-BL616 outputs are held still once an external
// companion (the shield's RP2040) has been seen, using the companion's own rule
// (fpga_companion.v spi_ext: m0s[2] driven low once = external MCU present, for
// good). Why: Darius, first Tang, same board -- 42bc296 (CRT doubler, no BL616
// pins) OK, fed7ab0 (pins, old doubler) OK, 93e1e32 (both) green screen in
// minutes with the CPU and sound still running. spi_dir mirrors every byte the
// FPGA sends to EITHER companion, so with the shield it was toggling a pin for
// nothing. Leading hypothesis, not proven: that switching noise plus the
// doubler's activity against the standing #121 SDRAM DQ margin. With no shield
// the pins must toggle; they drive at 4 mA (pcehero_nano.cst) to cut the noise.
wire bl616_dir, bl616_irqn;
reg  companion_ext = 1'b0;                 // power-on 0, never cleared
always @(posedge clk_pixel) if (m0s[2] == 1'b0) companion_ext <= 1'b1;
assign spi_dir  = companion_ext ? 1'b0 : bl616_dir;
assign spi_irqn = companion_ext ? 1'b1 : bl616_irqn;

fpga_companion fpga_companion_inst (
    .clk   (clk_pixel),
    .reset (~pll_locked),

    .buttons  ({osd_button, 1'b0}),   // #177: S1 = OSD button, see above

    .m0s      (m0s),
    .spi_sclk (spi_sclk),
    .spi_csn  (spi_csn),
    .spi_dir  (bl616_dir),   // #189: to the on-board BL616 via spi_dir (pin 75)
    .spi_dat  (spi_dat),
    .spi_irqn (bl616_irqn),  // #189: via spi_irqn (pin 69)

    .keyboard          (companion_keyboard),   // #32: unconsumed again --
                                                // reverted, see joypad_inst's
                                                // own comment below
    .joystick0         (joystick0),
    .joystick0_console (joystick0_console),    // #32: bits 2/3 now decoded
                                                // (Select/Run) -- see the
                                                // joypad_inst comment
    .joystick1         (joystick1),            // #153: P2 via joypad's multitap
    .joystick1_console (joystick1_console),    // #153: P2 Select/Run
    .ws2812_color      (),                     // this build's WS2812 stays a
                                                // defined low, see `ws2812` below

    .osd_strobe (companion_osd_strobe),
    .osd_start  (companion_osd_start),
    .osd_data   (companion_osd_data),          // #32/F12 OSD: composited onto
                                                // the video path below (osd_u8g2_inst)

    .system_reset       (companion_system_reset),
    .system_turbo       (companion_system_turbo),
    .system_turbo_boot  (companion_system_turbo_boot),
    .system_scanlines   (companion_system_scanlines),
    .system_wide_screen (companion_system_wide_screen),
    .system_stereo      (companion_system_stereo),
    .system_second_scc  (companion_system_second_scc),
    .system_volume      (companion_system_volume),
    .system_pal         (companion_system_pal),
    .system_keyboard    (companion_system_keyboard),
    .system_db9_port    (companion_system_db9_port),
    .system_autofire    (companion_system_autofire),
    .system_save        (companion_system_save),

    .sdc_inserted_strobe     (companion_sdc_inserted_strobe),
    .sdc_inserted_drive      (companion_sdc_inserted_drive),
    .sdc_inserted_size       (companion_sdc_inserted_size),
    .sdc_direct_strobe       (companion_sdc_direct_strobe),
    .sdc_direct_drive        (companion_sdc_direct_drive),
    .sdc_direct_start_sector (companion_sdc_direct_start_sector),

    .sdc_mcu_read_req_toggle  (companion_sdc_mcu_read_req_toggle),
    .sdc_mcu_read_sector      (companion_sdc_mcu_read_sector),
    .sdc_mcu_read_ready_toggle(companion_sdc_mcu_read_ready_toggle),
    .sdc_mcu_buf_addr         (companion_sdc_mcu_buf_addr),
    .sdc_mcu_buf_dout         (companion_sdc_mcu_buf_dout),

    .sdc_card_ready (sdc_card_ready_sync2),
    .sdc_card_type  (sdc_card_type_sync2),

    .sdc_core_rw_want      (sdc_core_rw_want_sync2),
    .sdc_core_rw_lsector   (sdc_core_rw_lsector_sync2),
    .sdc_core_rw_reply_toggle (companion_sdc_core_rw_reply_toggle),
    .sdc_core_rw_reply_psector(companion_sdc_core_rw_reply_psector),
    .sdc_core_rw_local_busy(sdc_core_rw_local_busy_sync2),
    .sdc_core_rw_irq       (sdc_core_rw_irq_sync2)
);

// #31: the SD-card engine -- real hardware showed the actual bug this
// closes: F12's file picker opened, but every folder read back "no disk",
// because the companion's own file browser needs the MCU-initiated
// STATUS/MCU_READ direction (source/fpga_companion/sdc_mcu_read.v, wired
// above into fpga_companion_inst), which nothing implemented until now.
// This instance owns the real physical SD connection AND both the MCU-read
// arbiter and the core's own DIRECT-mode sequential read (rtl/
// rom_sdc_loader.v's own header has the full design).
//
// #31 round 7, 2026-09-24: the SDRAM write port is now REALLY wired.
// Round 21, 2026-09-25: that wiring is a plain want/ack handshake straight
// into rom_loader_inst (search "sdc_want_write") -- rom_loader.v itself
// now arbitrates the shared ROM-channel bus internally, replacing round 7's
// external top-level mux, which measured a real ~5 MHz clk_sys Fmax cost.
// Reread against how OSD trials actually happen in this
// ticket (F12 pressed AFTER the game is already running from flash) rather
// than Dennis's own "SD loading eventually replaces the flash-baked game"
// quote taken as "remove flash-boot at power-on": rom_loader.v (below)
// keeps its exact, unchanged, currently-working flash-boot path as the
// safe power-on default -- this module ADDS a mid-session reload, an
// OSD-picked file overwrites the SAME SDRAM ROM region rom_loader.v serves
// from, then a CPU-only soft reset (pcehero_nano_top.v's own sdc_soft_reset,
// search that name) restarts execution against the new bytes. Flash-boot
// itself is not modified, touched, or made conditional by any of this --
// zero regression risk to the one thing that has worked all session if
// this new path is never triggered (no OSD pick made).
wire        sdc_loading, sdc_load_done;
wire [15:0] sdc_sectors_total, sdc_sector_idx;
wire [15:0] sdc_rom_sectors;   // #137: sectors_total minus a skipped copier header
wire [3:0]  sdc_card_stat;
wire [1:0]  sdc_card_type;

// #31 round 22: the want/ack <-> req/busy protocol bridge for the SD
// write-catcher's own dedicated SDRAM port -- see this file's own
// sdcw_ram_addr/sdcw_b2_addr comment above and rtl/sdc_write_bridge.v's
// header. Unconditional (clk_sys glue, no SDRAM_BANK2 dependency of its
// own); sdcw_ram_busy is driven from the generate block below and tied 0
// at SDRAM_BANK2=0, where this dedicated port does not exist.
sdc_write_bridge sdc_write_bridge_inst (
    .clk           (clk_sys),
    .rstn          (sys_rst_n),
    .sdc_want_write(sdc_want_write),
    .sdc_write_addr(sdc_write_addr),
    .sdc_write_din (sdc_write_din),
    .sdc_write_ack (sdc_write_ack),
    .ram_addr      (sdcw_ram_addr),
    .ram_din       (sdcw_ram_din),
    .ram_req       (sdcw_ram_req),
    .ram_busy      (sdcw_ram_busy)
);

rom_sdc_loader #(
    .SDRAM_BASE (23'h000000),
    .SD_CLK_DIV (3'd2),
    .SD_SIMULATE(0),   // real hardware -- MUST be 0, see this parameter's own comment
    // #31 round 11 DIAGNOSTIC answered: capping at 4 sectors made no
    // difference (still hung on the very first one), ruling out "too
    // many repeated interrupts" as the cause -- see rom_sdc_loader.v's
    // own parameter comment. Back to 0 (real behaviour, uncapped) now
    // that the question is answered; the parameter itself is kept for
    // whoever picks up the real fix next.
    .DIAGNOSTIC_MAX_SECTORS(16'd0)
) rom_sdc_loader_inst (
    .clk    (clk_sys),
    .rstn   (sys_rst_n),
    .mcu_clk(clk_pixel),

    .sd_sclk (sd_sclk),
    .sd_cmd  (sd_cmd),
    .sd_dat0 (sd_dat[0]),
    .sd_dat1 (sd_dat[1]),
    .sd_dat2 (sd_dat[2]),
    .sd_dat3 (sd_dat[3]),

    .mcu_direct_strobe      (companion_sdc_direct_strobe),
    .mcu_direct_start_sector(companion_sdc_direct_start_sector),
    .mcu_inserted_strobe    (companion_sdc_inserted_strobe),
    .mcu_inserted_size      (companion_sdc_inserted_size),

    .mcu_read_req_toggle  (companion_sdc_mcu_read_req_toggle),
    .mcu_read_sector      (companion_sdc_mcu_read_sector),
    .mcu_read_ready_toggle(companion_sdc_mcu_read_ready_toggle),
    .mcu_buf_addr         (companion_sdc_mcu_buf_addr),
    .mcu_buf_dout         (companion_sdc_mcu_buf_dout),

    // #31 round 22: real GAME LOADING wiring -- want/ack handshake into
    // sdc_write_bridge_inst (below), which drives this module's own
    // DEDICATED port into pce_sdram_bank2.v (sdcw_*), arbitrated inside that
    // engine's own bank-0 request latch. Round 21's version (a plain
    // want/ack handshake straight into rom_loader_inst, arbitrated by that
    // module's own S_SDCWRITE states) regressed real hardware -- see
    // docs/RESUME_HERE.md's own round 21/22 entries -- so this module no
    // longer talks to rom_loader_inst at all.
    .sdc_want_write (sdc_want_write),
    .sdc_write_addr (sdc_write_addr),
    .sdc_write_din  (sdc_write_din),
    .sdc_write_ack  (sdc_write_ack),

    .loading        (sdc_loading),
    .load_done      (sdc_load_done),
    .ejected        (sdc_ejected),
    .sectors_total  (sdc_sectors_total),
    .sector_idx_out (sdc_sector_idx),
    .rom_sectors    (sdc_rom_sectors),
    .header_skipped (),
    .sd_card_stat   (sdc_card_stat),
    .sd_card_type   (sdc_card_type),
    .sd_card_ready  (sdc_card_ready_w),

    .core_rw_want          (sdc_core_rw_want_w),
    .core_rw_lsector       (sdc_core_rw_lsector_w),
    .core_rw_reply_toggle  (companion_sdc_core_rw_reply_toggle),
    .core_rw_reply_psector (companion_sdc_core_rw_reply_psector),
    .core_rw_local_busy    (sdc_core_rw_local_busy_w)
);

// #31 round 31: ROM_SZ was hardwired to 8'd4 (256K) for every SD-loaded
// ROM regardless of its real size (round 30 -- Bonk's Adventure is a real
// 384K ROM, mismapped by ~128K whenever it banks into its own upper
// content). Dennis confirms the SD card holds real HuCards of several
// sizes (256K/384K/512K/768K) -- round 30's bug is not Bonk-specific, it
// hits every non-256K game the same way. Decode ROM_SZ from the SD
// loader's own already-tracked `sdc_sectors_total` (set once per load
// from the real file size, stable well before `sdc_load_done` fires --
// rom_sdc_loader.v:595-598) instead of a guess. Exact 512-byte-sector
// counts for pce_top_extram.vhd's own supported size classes: 128K=256,
// 256K=512, 384K=768, 512K=1024, 768K=1536 sectors. Anything else (1MB+,
// or a size this table doesn't special-case) falls to ROM_SZ=0, that
// same file's own "1MB and others -> straight mapping" default -- correct
// for any straightforwardly-addressed cart, not just exactly-1MB ones.
// Latched on `sdc_load_done` (the same moment the post-load CPU soft-
// reset above fires, so the CPU never runs even one cycle against the
// new ROM's content under the OLD size decode) -- reset to 8'd4 at
// power-on, matching `roms/game.pce`'s own real 256K size for the
// flash-boot path, unchanged from before this round.
function [7:0] rom_sz_from_sectors;
    input [15:0] sectors;
    case (sectors)
        16'd256:  rom_sz_from_sectors = 8'h02; // 128K
        16'd512:  rom_sz_from_sectors = 8'h04; // 256K
        16'd768:  rom_sz_from_sectors = 8'h06; // 384K
        16'd1024: rom_sz_from_sectors = 8'h08; // 512K
        16'd1536: rom_sz_from_sectors = 8'h0C; // 768K
        default:  rom_sz_from_sectors = 8'h00; // straight mapping
    endcase
endfunction

reg [7:0] rom_sz_r = 8'd4;
always @(posedge clk_sys)
    if (sdc_load_done) rom_sz_r <= rom_sz_from_sectors(sdc_rom_sectors);
// #137: decoded from the header-less count -- a headered 512K file is 1025
// sectors on the card and would otherwise fall to straight mapping. MiSTer
// gets the same answer from ROM_SZ = romwr_a[23:12], where the +0x200 of a
// header sits below bit 12.

// #160: Overscan, MiSTer's "P1OH,Overscan,Hidden,Visible" (TurboGrafx16.sv
// 827d45f l.111/281/374: ReducedVBL = ~overscan = status[17]). The OSD list
// writes sysctrl's existing "A" value (sys_ctrl.v system_wide_screen, reset
// 0): 0 = Hidden (VCE shows 231 lines, 23-253), 1 = Visible (242, 19-260).
// VIDEO_VBL only marks the lines; pce_scandoubler draws VBL lines black
// (MiSTer crops them in video_mixer instead). The VDC's sync/IRQ do not use
// it; huc6260 also gates its MULTIRES latch on the same window, as MiSTer.
// Quasi-static level from clk_pixel, 2-FF synced like pad_turbo_sync.
// companion_system_wide_screen is declared above (l.~1070), no forward use.
(* async_reg = "true" *) reg [1:0] overscan_vis_sync = 2'b00;
always @(posedge clk_sys) overscan_vis_sync <= {overscan_vis_sync[0], companion_system_wide_screen};
wire overscan_visible = overscan_vis_sync[1];

// #161: Border colour, MiSTer's "P1OF,Border Color,Original,Black"
// (TurboGrafx16.sv 827d45f l.112/375: BORDER_EN = ~status[15]). The OSD
// list writes sysctrl's existing "C" value (sys_ctrl.v system_second_scc,
// reset 0, unused by this core until now): 0 = Original, 1 = Black.
// BORDER_EN=1 lets huc6260 draw the VDC border in the game's colour;
// BORDER_EN=0 (RC1's hardwired value) forces it black (source/mist/
// huc6260.vhd l.329, same as MiSTer's). Quasi-static level from
// clk_pixel, 2-FF synced like overscan_vis_sync. companion_system_second_scc
// is declared above (l.~1071), no forward use.
(* async_reg = "true" *) reg [1:0] border_black_sync = 2'b00;
always @(posedge clk_sys) border_black_sync <= {border_black_sync[0], companion_system_second_scc};
wire border_en = ~border_black_sync[1];

// #103: USE_INTERNAL_RAM follows the WRAM_SDRAM / WRAM_BRAM knobs -- either
// external client needs pce_top's own four work-RAM blocks freed. 1 = the
// four on-chip work-RAM blocks; 0 = freed, work RAM served externally.
pce_top #(.USE_INTERNAL_RAM((WRAM_SDRAM || WRAM_BRAM) ? 0 : 1)) pce (
.RESET            (core_reset),
    .COLD_RESET       (cold_reset),
    .CLK              (clk_sys),
    .ROM_RD           (o_rom_rd),
    .ROM_RDY          (rom_rdy),   // low stalls the CPU while a byte is fetched
    .ROM_A            (o_rom_a),
    .ROM_DO           (rom_do_pce),   // #150: rom_flip applied, see rom_do's declaration
    // 0x04 selects 256 KB, and the core uses it to MIRROR the HuCard across
    // the CPU's 2 MB space -- see pce_top_extram.vhd's `rom_sz` decode. An
    // earlier comment here claimed this port was unused; that was wrong, the
    // usage is lowercase and a case-sensitive grep missed it.
    //
    // The reason given here before was WRONG: it claimed the reset vector
    // sits at the top of the 2 MB space and that mirroring is what makes the
    // first fetch land inside the ROM. It is not. At reset the HuC6280 sets
    // MPR7 = $00, so logical $E000-$FFFF maps to physical $000000-$001FFF and
    // the vector is read from $001FFE -- inside a 256 KB image with or without
    // mirroring. R-Type II confirms it: 0x1FFE holds 27 e1, i.e. $E127.
    //
    // Mirroring still matters, just later: once the game reprograms its MPRs
    // it can address banks beyond the image, and rom_sz decides what those
    // read back as. #31 round 31: was hardwired 8'd4 -- now decoded per-load
    // from the SD loader's own real file size, see rom_sz_r above.
    .ROM_SZ           (rom_sz_r),
    .ROM_POP          (1'd0),
    .ROM_CLKEN        (o_rom_clken),
    .BRM_A            (o_brm_a),
    .BRM_DI           (o_brm_di),
    .BRM_DO           (8'd0),
    .BRM_WE           (o_brm_we),
    .VRAM0_A          (o_vram0_a),
    .VRAM0_DO         (o_vram0_do),
    .VRAM0_RD         (o_vram0_rd),
    .VRAM0_WE         (o_vram0_we),
    .VRAM0_DI         (vram_dout),
    .VRAM1_A          (o_vram1_a),
    .VRAM1_DO         (o_vram1_do),
    .VRAM1_RD         (o_vram1_rd),
    .VRAM1_WE         (o_vram1_we),
    .VRAM1_DI         (16'd0),
    .GG_EN            (1'd0),
    .GG_CODE          (129'd0),
    .GG_RESET         (1'd0),
    .GG_AVAIL         (o_gg_avail),
    .SP64             (1'd0),
    .SGX              (1'd0),
    .JOY_OUT          (o_joy_out),
    .JOY_IN           (joypad_joy_in),
    .CD_EN            (1'd0),
    .EXT_RAM_A        (o_ext_ram_a),
    .EXT_RAM_DO       (o_ext_ram_do),
    .EXT_RAM_DI       (wram_ext_di),   // #103: SDRAM-backed work RAM (inert at WRAM_SDRAM=0)
    .EXT_RAM_CE       (o_ext_ram_ce),
    .EXT_RAM_RD       (o_ext_ram_rd),
    .EXT_RAM_WR       (o_ext_ram_wr),
    .EXT_RAM_CPU_CE   (wram_cpu_ce),   // #103: W_REL release for wram_sdram
    .AC_EN            (1'd0),
    .ADRAM_A          (o_adram_a),
    .ADRAM_DI         (o_adram_di),
    .ADRAM_DO         (4'd0),
    .ADRAM_WE         (o_adram_we),
    .ADRAM_RD         (o_adram_rd),
    .CD_STAT          (8'd0),
    .CD_MSG           (8'd0),
    .CD_STAT_GET      (1'd0),
    .CD_COMM          (o_cd_comm),
    .CD_COMM_SEND     (o_cd_comm_send),
    .CD_DOUT_REQ      (1'd0),
    .CD_DOUT          (o_cd_dout),
    .CD_DOUT_SEND     (o_cd_dout_send),
    .CD_REGION        (1'd0),
    .CD_RESET         (o_cd_reset),
    .CD_DATA          (8'd0),
    .CD_WR            (1'd0),
    .CD_DATA_END      (o_cd_data_end),
    .CD_DM            (1'd0),
    .CD_FIFO_HALFFULL (o_cd_fifo_halffull),
    .CDDA_SL          (o_cdda_sl),
    .CDDA_SR          (o_cdda_sr),
    .ADPCM_S          (o_adpcm_s),
    .PSG_SL           (o_psg_sl),
    .PSG_SR           (o_psg_sr),
    .BG_EN            (1'b1),
    .SPR_EN           (1'b1),
    .GRID_EN          (2'd0),
    .CPU_PAUSE_EN     (1'd0),
    .BORDER_EN        (border_en),          // #161
    .ReducedVBL       (overscan_visible),   // #160
    .VIDEO_DCC        (o_video_dcc),
    .VIDEO_R          (o_video_r),
    .VIDEO_G          (o_video_g),
    .VIDEO_B          (o_video_b),
    .VIDEO_BW         (o_video_bw),
    .VIDEO_CE         (o_video_ce),
    .VIDEO_CE_FS      (o_video_ce_fs),
    .VIDEO_VS         (o_video_vs),
    .VIDEO_HS         (o_video_hs),
    .VIDEO_HBL        (o_video_hbl),
    .VIDEO_VBL        (o_video_vbl),
    // #87 round-18 GAO taps: CPU-side VDC0 register-write bus (registered in
    // pce_top_extram.vhd off CPU_CE/CPU_WR_N/CPU_DO/CPU_A/CPU_VDC0_SEL_N).
    .DBG_VDC_AR       (w_dbg_vdc_ar),
    .DBG_VDC_WDATA    (w_dbg_vdc_wdata),
    .DBG_VDC_WSTB     (w_dbg_vdc_wstb),
    .DBG_VDC_ARMAX    (w_dbg_vdc_armax),
    .DBG_VDC_INITDONE (w_dbg_vdc_initdone),
    .DBG_CPU_WR       (w_dbg_cpu_wr)
);

// ---------------------------------------------------------------------------
// memory: VRAM in SDRAM
//
// #24 (2026-09-06): `pce_slots` is gone from this build. It generated a
// VIDEO_CE-restarted four-phase cycle for `memory_ctrl`, and later just a dot
// edge for `pce_sdram_ctrl`; #86 moved the sync source into the controller
// itself (`video_ce` + failsafe), so nothing here needs the phases. The file
// stays in the tree -- `pcehero_rom_top.v` (the protected reference build)
// still instantiates it -- but `build_nano*.tcl` no longer compiles it.

// VRAM: BLOCK RAM OR SDRAM
// ------------------------
// **VRAM_BRAM = 1 puts VRAM in block RAM, the way MiSTer does.**
//
// This does not fix the VDP path through memory_ctrl -- it DELETES it, and
// with it a whole class of bug that consumed 2026-08-25:
//
//   * the phase alignment between pce_slots and the VDC
//   * VDP write capture -- the VDC drives RAM_WE combinationally for one dot
//     period and an aligned memory cycle has to catch that transient
//   * dot-clock fragility: which (dhclk,dlclk) corners exist depends on a dot
//     clock the GAME changes at runtime, and logic keyed to a corner that
//     stops occurring simply stops working
//
// It is also the VDC's native timing. huc6270 has no ack, no busy and no wait
// -- it was adapted by MiSTer to talk to fixed-latency block RAM, which is
// exactly what this is. Driving it from o_vram0_* directly is right here:
// the registered vram_addr_r below existed only because the path ended at
// memory_ctrl's SdrAdr registers on clk_ram with 11.57 ns for a deep
// combinational mux. A block RAM on clk_sys gives the full 23 ns, as MiSTer's
// does.
//
// **BUDGET IS THE RISK.** 32K x 16 = 512 Kbit needs 32 of the GW2AR-18C's 46
// blocks, plus ~8 for the PSG volume table, 1 for the palette and ~2 for
// pce_scandoubler's line buffers: about 43 of 46. If synthesis will not fit it, set
// VRAM_BRAM to 0 and everything reverts to the SDRAM path unchanged.
// **0 again: work RAM needs the blocks more than VRAM does.**
//
// VRAM in block RAM cost 32 of 46 blocks and took the design to 46/46 with
// nothing spare -- and it was argued from a false premise anyway. The VDC was
// never attempting VRAM writes, because the CPU was executing garbage for want
// of a working stack.
//
// Work RAM is only 4 blocks and is not optional: the stack and zero page both
// live in it. VRAM goes back through memory_ctrl, whose VDP path was never
// actually shown to be broken -- nothing ever asked it to write.
// **1: make power-up state deterministic.**
//
// A different argument from the timing one, and a better one.
//
// SDRAM contains random garbage at power-up. VRAM lives there, and the VDC
// reads it continuously -- so if the game reads VRAM back, it sees different
// data on every boot and can take different paths. **That is the only
// genuinely random thing left in the machine**, and boot-to-boot variation is
// the symptom we cannot explain.
//
// Block RAM powers up **zeroed and identical every time**. MiSTer has never
// had this problem because its VRAM is block RAM -- which is also rule
// minus-one question 2: match the known-good implementation.
//
// Ruled out as the cause of the variation: clock rate (uniform, cannot vary
// between boots), timing margin (2% and 10.8% behave the same), refresh,
// power, the loader, work RAM, and ROM corruption.
//
// **Cost:** VRAM in block RAM previously gave 43.5 MHz against a 43.2
// constraint. That was measured with seventeen debug ports competing for
// placement, all now removed, so it should do better. If margin collapses
// again, that is the trade -- determinism bought with headroom.
//
// It fits: proven by build, 46/46, not by my arithmetic, which has been wrong
// five times.
//
// **BACK TO 0, AND THE EXPERIMENT WAS VOID.** It fits, but it does not TIME.
// The build (bc849e1) came out at 41.966 MHz against the 43.2 MHz constraint
// -- a real -2.9% failure with ELEVEN same-domain setup violations, up from
// one, every single path sourced at CPU/CORE/MCODE and fanning out to VDC
// register clock-enables.
//
// That is the CPU-to-VDC write path: the exact mechanism the experiment was
// meant to test. So a hardware reading off that build could not have told
// "block RAM removed the randomness" apart from "eleven new failing paths
// added fresh randomness" -- and the second is at least as likely. Confound,
// not a result. The PC correctly declined to flash it.
//
// It is also NOT strippable this time. The previous violation came from our
// own debug ports and vanished when they went. This one comes from BSRAM at
// 46/46 with zero spare, leaving placement no room to route the write path.
// Architectural, so there is no cheap fix to reach for.
//
// Determinism is still worth having, but it has to be bought some other way --
// zeroing VRAM in SDRAM from the loader costs no block RAM and no timing. That
// is a CHANGE though, and the diagnostic below is a MEASUREMENT. Measure
// first: find out where the interrupt dies before altering anything else.
//
// #104: set to 1 (with WRAM_SDRAM = 1 above and clocks_slow) to build the
// route-B "look" bitstream. The 46/46 BSRAM + CPU->VDC-CE timing failure the
// note above describes is real -- #104's answer to it is to drop clk_sys to
// 42.1875 MHz (a frequency the design meets), NOT to strip the cone. The
// permanent fix (pipeline the CPU->VDC register CE cone) is #103's remaining
// work. Revert to 0 for the functional baseline.
localparam VRAM_BRAM = 1;

// **#101 EXPERIMENT: un-gate the VDC VRAM read from `sync`.** Default 0 => the
// bitstream is byte-identical to a build against source/nanomig/sdram.sv. 1 =>
// the chipset read launches CMD_ACTIVE as soon as it is pending instead of
// waiting for its dot's sync edge -- sim/vram91_ungate_results.txt measured
// that at 0/8903 stale (was 8877/8903 = the #91 delta=1 garble) at 5.37 and
// 7.16 MHz; 10.74 MHz still fails on throughput. The refresh time base and the
// CPU port stay sync-gated. Reversible: set this back to 0 (identical bitstream)
// or point build_nano.tcl back at source/nanomig/sdram.sv. Forwarded to
// pce_sdram_ctrl -> rtl/sdram_ungated.sv (.UNGATE_CHIPSET).
localparam UNGATE_VDC_SYNC = 0;

wire [15:0] vram_dout;
wire [15:0] vram_dout_sdram;

// Kept for the VRAM_BRAM = 0 path. See the note above on why registering was
// necessary there and is not here.
reg [14:0] vram_addr_r;
reg [15:0] vram_din_r;
reg        vram_we_r;
// **vram_rd_r belongs in this block with its siblings, and leaving it out was a
// real bug.** Build 1 of build_nano.tcl produced 25 severe clk_sys -> clk_ram
// setup violations, worst -7.054 ns against an 11.574 ns period, every one
// sourced from pce/VDC0/SPR_FETCH_CNT_5_s3/Q and fanning into pce_sdram_ctrl's
// ch_addr/ch_din/vram_dout clock enables.
//
// Cause: o_vram0_rd is a COMBINATIONAL output of the VDC in the clk_sys domain,
// and it was wired straight into a clk_ram-domain enable condition. So a long
// combinational path out of a sprite fetch counter had to settle across ~40
// register enables inside one clk_ram period.
//
// The comment above this module's port map already said the VRAM port is driven
// "from REGISTERED copies". Three of the four were. The fourth was the one I
// added, and it broke the pattern the block exists to enforce.
reg        vram_rd_r;
always @(posedge clk_sys) begin
    vram_addr_r <= o_vram0_a[14:0];
    vram_din_r  <= o_vram0_do;
    vram_we_r   <= o_vram0_we;
    vram_rd_r   <= o_vram0_rd;
end

generate
if (VRAM_BRAM) begin : g_vram_bram
    // #96 (2026-09-07): reference-shaped VRAM. rtl/vram_bram.vhd wraps the
    // vendor-neutral dpram (rtl/dpram.vhd) -- the same BSRAM entity
    // source/mister's pce_top wires VRAM0 to, and the one every VRAM_BRAM = 0
    // build packs cleanly (20/46). Replaces an inferred
    // `reg [15:0] vram_mem [0:32767]` whose attribute-form
    // `(* syn_ramstyle *)` gowinsynthesis ignores -- the 2026-09-07
    // measurement built it partly from fabric (~6400 LUT4 / ~2500 reg over
    // baseline, @build). 32768 x 16, uninitialised like real hardware,
    // one synchronous port, one-clock read latency, write-first (matches the
    // reference read-during-write contract; the old array was read-first).
    vram_bram vram0_bram (
        .clk  (clk_sys),
        .addr (o_vram0_a[14:0]),
        .din  (o_vram0_do),
        .we   (o_vram0_we),
        .dout (vram_dout)
    );
end else begin : g_vram_sdram
    assign vram_dout = vram_dout_sdram;
end
endgenerate

wire [7:0]  ram_dout;
wire        ram_busy;
wire [7:0]  rom_do;
wire        rom_hit;
wire        loading, rom_ok, sdram_ok;

// #150: bit-reversed US HuCard dumps (e.g. Cadash (U)) boot as-is. MiSTer's
// TurboGrafx16.sv:776 reverses every byte on load behind a MANUAL OSD switch
// ("ROM Data Swap", status[3]); here the same reversal is switched on
// automatically. Detect: the reset vector's high byte (ROM offset 0x1FFF,
// header already stripped by rom_sdc_loader) is < $E0 as stored but >= $E0
// bit-reversed -- a real card boots from bank 0 at $E000-$FFFF, so a sane
// vector's high byte is always >= $E0. 0x1FFF arrives after bank 0 is
// already in SDRAM, so the reversal is applied on the CPU's ROM read path
// (pce_top's ROM_DO), not the write path. Re-decided on every SD load; 0 at
// power-up.
function [7:0] bitrev8;
    input [7:0] b;
    bitrev8 = {b[0], b[1], b[2], b[3], b[4], b[5], b[6], b[7]};
endfunction

reg rom_flip = 1'b0;
always @(posedge clk_sys)
    if (sdc_want_write && sdc_write_addr == 23'h001FFF)
        rom_flip <= (sdc_write_din < 8'hE0) && (bitrev8(sdc_write_din) >= 8'hE0);

assign rom_do_pce = rom_flip ? bitrev8(rom_do) : rom_do;
// #103: rom_rdy_ldr, the ldr_ram_* / wc_ram_* nets, the p2-port mux, rom_rdy
// and localparam WRAM_SDRAM are all declared up near the pce_top instance
// (that instance's generic + EXT_RAM_DI need them, and Gowin forbids a
// localparam forward reference).
wire        verified_out;   // reached the verify: flash read + full copy done
wire [3:0]  ldr_state;      // rom_loader's state
wire [2:0]  mem_cstate;     // pce_sdram_ctrl's state -- the untested read path
wire        mem_sync;
wire [3:0]  mem_sdst;
wire        mem_p2ack;

// The loader owns memory_ctrl's CPU port: first to copy the HuCard from flash
// into SDRAM, then to serve the CPU's fetches from it. Serial rather than
// arbitrated -- the two phases never overlap, so there is no arbiter to get
// wrong. `loading` holds the core in reset until the ROM is there.
// **DUMMY_READ back to 0.** The throwaway read between the copy and the verify
// is the newest code in this path and the hardware points straight at it:
// >=65536 accesses completed (so the handshake WORKS -- my prediction that it
// never moved data was wrong) but `verified_out` never set, so the loader gets
// through the copy and dies at or after S_DUMMY.
//
// What it cost to have it: `sdram_ok` may sit on the unreliable
// write-to-read turnaround read. That is a DIAGNOSTIC being slightly wrong.
// What it costs to keep it: the machine does not boot. Easy trade.
// **VERIFY_READ = 0: copy, then release, exactly as the original core does.**
// `source/src/pc_engine/pce_top.vhd`'s BOOT_REL asserts ROM_RESET_N straight
// after the copy and never reads anything back. Our S_VERIFY is an invention of
// this port, it is the first read pce_sdram_ctrl ever performs, and the loader
// hangs in it on hardware. Checking the original beat three rounds of reasoning
// about the handshake.
wire rom_match, any_bad, first_ok, scan_done, verify_ran;
// ram_wword / ram_din16 / ldr_ram_wword / ldr_ram_din16 are declared with the
// #103 p2-port mux, up near the pce_top instance.
wire [7:0] first_byte_rd;
wire [2:0] bad_blk;
wire [3:0] bad_cnt;

// **FULL_VERIFY is OFF from build 29.**
//
// Build 28 came in at clk_sys 43.127 MHz against a 43.2 MHz floor -- genuinely
// failing, non-zero TNS, two real violations. The verify machinery is a two-pass
// 512 K-access scan, two 16-bit checksum accumulators and an 8x16 block array,
// and NOTHING now reads its results: the LEDs carry rom_loader's state instead.
//
// It did its job. It proved the ROM in SDRAM does not match flash, which is what
// sent us to the original core and turned up both real faults -- the byte-masked
// bulk load and the missing back-pressure. Keeping it now costs margin and buys
// nothing.
//
// With it off the loader takes the original's BOOT_REL path: copy done, release
// the core.
// **The lean loader.** rom_loader.v was restored to its 26-Aug form -- the last
// version the reference build synthesised clean -- plus back-pressure, which is
// the only change that is a fix rather than an instrument. It has no parameters.
//
// The nano build is PARKED: it has never booted the game in eighteen builds, its
// timing is marginal, and the reference build is the one with a boot rate to
// improve. This instantiation exists so the repo still elaborates.
// **WORD_WRITE(0), 2026-09-04.** Round 10 (WORD_WRITE(1) alone) did NOT fix
// #75 -- it changed $0138 from $CC to $0C04 (= {ROM[$0139], a STALE
// ROM[$0136]}), with the wrong value already present in the loader's own
// ram_din16 output before it ever reaches the controller. That is the exact
// mechanism `3ac5307` measured and fixed with flash_reader's `hold` back-
// pressure ("a missed EVEN byte leaves hold_lo stale and the word is written
// anyway, with a wrong low half") -- restored below. Testing `hold` alone
// against the well-characterised byte-mode baseline ($CC), one variable.
rom_loader #(.WORD_WRITE(0), .SKIP_FLASH_COPY(NO_BUILTIN_ROM)) loader (
    .clk        (clk_sys),
    .rstn       (rst_cnt[17]),
    .mem_ready  (mem_ready),
    .ram_dout_w (SDRAM_BANK2 ? rom_b2_dout_w : ram_dout_w),
    .ram_dout_w2(SDRAM_BANK2 ? rom_b2_dout_w2 : 32'd0),  // #wideline: old engine has no 2nd word
    .mspi_sclk  (mspi_sclk),
    .mspi_cs    (mspi_cs),
    .mspi_mosi  (mspi_mosi),
    .mspi_miso  (mspi_miso),
    .ram_addr   (ldr_ram_addr),
    .ram_din    (ldr_ram_din),
    .ram_din16  (ldr_ram_din16),
    .ram_wword  (ldr_ram_wword),
    .ram_req    (ldr_ram_req),
    .ram_write  (ldr_ram_write),
    .ram_dout   (SDRAM_BANK2 ? rom_b2_dout : ram_dout),
    .ram_busy   (SDRAM_BANK2 ? rom_b2_busy : ram_busy),
    .cache_invalidate(sdc_load_done),
    .rom_a      (o_rom_a),
    .rom_rd     (o_rom_rd),
    .rom_clken  (o_rom_clken),
    .rom_do     (rom_do),
    .rom_hit    (rom_hit),
    .rom_rdy    (rom_rdy_ldr),
    .loading    (loading),
    .rom_ok     (rom_ok),
    .sdram_ok   (sdram_ok)
);

// #103: the work-RAM SDRAM client. Inert at WRAM_SDRAM = 0 (EXT_RAM_SEL is
// constant 0 with USE_INTERNAL_RAM = 1, so its FSM never leaves idle:
// wram_active = 0, wram_rdy = 1). See the localparam note above. Still
// instantiated unconditionally at WRAM_BRAM = 1 -- EXT_RAM_SEL is real either
// way -- but wram_active_eff / wram_rdy_eff / wram_ext_di ignore its outputs
// then, in favour of the probe below.
wram_sdram wram (
    .clk       (clk_sys),
    .rstn      (rst_cnt[17]),
    .loading   (loading),
    .mem_ready (mem_ready),
    .ext_ce    (o_ext_ram_ce),
    .ext_rd    (o_ext_ram_rd),
    .ext_wr    (o_ext_ram_wr),
    .ext_a     (o_ext_ram_a),
    .ext_do    (o_ext_ram_do),
    .ext_di    (wram_sdram_ext_di),
    .cpu_ce    (wram_cpu_ce),   // #103: release W_REL on the CPU's advance
    .wram_rdy  (wram_rdy),
    .ram_addr  (wc_ram_addr),
    .ram_din   (wc_ram_din),
    .ram_req   (wc_ram_req),
    .ram_write (wc_ram_write),
    .ram_dout  (SDRAM_BANK2 ? wram_b2_dout : ram_dout),
    .ram_busy  (SDRAM_BANK2 ? wram_b2_busy : ram_busy),
    .active    (wram_active)
);

// #120: the CPU work-RAM block-RAM client -- see rtl/wram_bram.vhd's header
// for the sim proof that the no-stall wiring below (wram_bram_rdy tied high)
// is safe. Real fan-in (the same EXT_RAM_A/_DO/_WR nets wram_sdram taps
// above), so this is a live instance for BSRAM/placement purposes at
// WRAM_BRAM = 1, not dead logic Gowin can strip. Instantiation itself is
// gated, not just its output -- WRAM_BRAM = 0 must elaborate with NO extra
// block RAM in the design, or the "ships bit-identical" claim above is false
// and every build at that setting silently spends an 8 KB BSRAM instance on
// nothing.
generate
if (WRAM_BRAM) begin : g_wram_bram
    wram_bram wram_bram_probe (
        .clk  (clk_sys),
        .addr (o_ext_ram_a[12:0]),
        .din  (o_ext_ram_do),
        .we   (o_ext_ram_ce & o_ext_ram_wr),
        .dout (wram_bram_dout)
    );
end else begin : g_no_wram_bram
    assign wram_bram_dout = 8'h00;   // unused -- WRAM_BRAM=0 never selects it
end
endgenerate

// ---------------------------------------------------------------------------
// SDRAM refresh. **This was tied to 1'b1, which disabled refresh entirely.**
//
// memory_ctrl only issues an auto-refresh when bus_rfsh_n is LOW:
//
//     else if( bus_rfsh_n == 0 && video_dlclk == 1 && vram_write == 0 )
//         SdrSta <= 3'b010;   //-- refresh
//
// In MSXHeroTN that pin came straight from the Z80's RFSH_N, which pulses low
// once per M1 cycle -- its own comment counts ">100k ciclos RFSH del Z80 por
// frame". The controller never had a refresh timer of its own; it piggybacked
// on the CPU. The HuC6280 has no equivalent signal, so tying it high looked
// harmless and silently switched refresh off for good.
//
// Why VRAM survived that and the ROM did not: the VDC reads VRAM continuously,
// and every row activation refreshes that row as a side effect. Phase 1.2 and
// 1.3 therefore looked fine. The HuCard is written once into bank 0 and then
// left alone, so nothing kept it alive -- and address 0 is written FIRST and
// verified LAST, sitting untouched for the whole ~48 ms copy. That is the one
// byte most likely to have decayed, which is why the read-back never passed.
//
// So: one refresh per 7.8 us is required (8192 rows / 64 ms). The window is
// 8 cycles wide -- 185 ns, four phases -- so at least one video_dlclk==1 slot
// always falls inside it, and it opens every 128 cycles (2.96 us). Even if
// only a single refresh lands per window that is 2.6x the requirement, and the
// cost is under 2% of the VDP's slots.
// **RATE DOUBLED, 2026-08-26.** Was a 7-bit counter: an 8-cycle window every
// 128 cycles (2.96 us). That assumed every window produces a refresh, but
// memory_ctrl only refreshes when it can steal a VDP slot:
//
//     else if( bus_rfsh_n == 0 && video_dlclk == 1 && vram_write == 0 )
//
// so any window overlapping a VDP write is skipped. With VRAM back in SDRAM
// and the VDC now genuinely writing, skipped windows are no longer rare.
//
// And the ROM lives in this same SDRAM, verified ONCE at load and never again.
// If refresh falls short it decays afterwards -- which is exactly what
// `rom_mismatch` firing on some boots and not others looks like.
//
// 6 bits: an 8-cycle window every 64 cycles (1.48 us), so roughly 5x the
// 7.8 us requirement even if most windows are lost. Costs about 3% of VDP
// slots, which is cheap against a ROM that rots.
// **REVERTED to 7 bits.** Doubling the rate did not stop the ROM corruption
// and cost 8% of timing margin -- clk_sys Fmax fell from 47.237 MHz to 43.658
// against a 43.2 constraint. Two changes at once, and one undid the other.
reg [6:0] rfsh_cnt = 0;
always @(posedge clk_sys) rfsh_cnt <= rfsh_cnt + 1'b1;
wire rfsh_n = |rfsh_cnt[6:3];

pce_sdram_ctrl #(
    .SYNC_DELAY       (3),    // #86: the pick -- one dot-cycle of window margin
    .FAILSAFE_CLKRAM  (20),   // #86: free-run sync only while VIDEO_CE is quiet
    .UNGATE_CHIPSET   (UNGATE_VDC_SYNC)   // #101, default 0 = no change
) memory (
    .clk_27m      (clk_sys),      // the sequencer is phase-driven, not
    .clk_108m     (clk_ram),      // ratio-driven -- see docs/INTEGRATION.md
    .clk_sdram    (clk_ram_sdram),// the CHIP's clock: 270 deg shifted
    .bus_reset_n  (sys_rst_n),   // NOT reset_n -- see the reset comment
    .video_ce     (o_video_ce),  // #86: the sync source -- VDC dot strobe
    .sync_tick_27m(mem_sync_tick),// clk_sys copy of sync, for the VRAM clear

    // CPU/ROM port, driven by rom_loader
    .ram_din      (ram_din),
    .ram_din16    (ram_din16),  // WORD_WRITE(1): the assembled 16-bit word
    .ram_wword    (ram_wword),  // WORD_WRITE(1): DQM 00 for the ROM copy
    .ram_req      (ram_req),
    .ram_write    (ram_write),
    .ram_addr     (ram_addr),
    .bus_rfsh_n   (rfsh_n),   // NOT 1'b1 -- see above
    .mem_ready    (ctrl_mem_ready),   // #112: muxed into the real `mem_ready` below
    .ram_dout_w   (ram_dout_w),
    .ram_dout     (ram_dout),
    .ram_busy     (ram_busy),

    // VRAM port, from REGISTERED copies -- see the always block above.
    // With VRAM in block RAM the VDP port is unused. Writes are held off so
    // the controller never issues a VDP access; its slots simply go idle.
    // #112: also forced off at SDRAM_BANK2=1, on top of VRAM_BRAM -- see
    // that localparam's comment. This is the other half (with `ram_req`
    // above) of guaranteeing `memory` can never assert a real write, hence
    // never drive IO_sdram_dq, which the real engine shares this pin with.
    .vram_din     (vram_clearing ? 16'd0 : vram_din_r),
    .vram_write   (SDRAM_BANK2 ? 1'b0
                                : (vram_clearing ? 1'b1
                                                  : (VRAM_BRAM ? 1'b0 : vram_we_r))),
    .vram_addr    (vram_clearing ? {2'b00, vclr_cnt[14:0]}
                                 : {2'b00, vram_addr_r}),
    .vram_dout    (vram_dout_sdram),

    // **The addition.** Assert the chipset port only when the VDC is really
    // asking, so idle slots fall through to the CPU. During the VRAM clear
    // we are driving the writes ourselves, so no read is wanted.
    .vram_rd      (vram_clearing ? 1'b0 : vram_rd_r),
    .cstate_out   (mem_cstate),
    .dbg_sync     (mem_sync),
    .dbg_sdst     (mem_sdst),
    .dbg_p2ack    (mem_p2ack),

    // #112: rerouted to local nets -- the mux after this instance (and
    // pce_sdram_bank2's own instance, in the generate block below) decides
    // which of these actually reaches the chip. IO_sdram_dq is the one
    // exception, wired straight through either way -- see SDRAM_BANK2's
    // comment for why that's safe once ram_req/vram_write are both forced 0.
    .O_sdram_clk  (ctrl_O_sdram_clk),
    .O_sdram_cke  (ctrl_O_sdram_cke),
    .O_sdram_cs_n (ctrl_O_sdram_cs_n),
    .O_sdram_cas_n(ctrl_O_sdram_cas_n),
    .O_sdram_ras_n(ctrl_O_sdram_ras_n),
    .O_sdram_wen_n(ctrl_O_sdram_wen_n),
    .IO_sdram_dq  (IO_sdram_dq),
    .O_sdram_addr (ctrl_O_sdram_addr),
    .O_sdram_ba   (ctrl_O_sdram_ba),
    .O_sdram_dqm  (ctrl_O_sdram_dqm)
);

// #112 (SDRAM_BANK2=1 only): the bank-interleaved engine + its two client
// adapters. Fully excluded by this generate at SDRAM_BANK2=0 -- no extra
// LUT/BSRAM/pin from this block in that build, same guarantee WRAM_BRAM's
// own probe gives.
generate
if (SDRAM_BANK2) begin : g_sdram_bank2

    // #126: cache OFF for ROM -- rom_loader.v already has its own line cache,
    // so every request reaching here is already a line miss (measured: zero
    // benefit, 8.00 clk_sys sequential either way). See the module header.
    pce_sdram_bank2_client #(.ENABLE_CACHE(0), .WIDE_LINE(1)) rom_client (
        .clk        (clk_sys),
        .rstn       (rst_cnt[17]),
        .ram_din16  (ldr_ram_din16),
        .ram_wword  (ldr_ram_wword),
        .ram_din    (ldr_ram_din),
        .ram_req    (ldr_ram_req),
        .ram_write  (ldr_ram_write),
        .ram_addr   (ldr_ram_addr),
        .ram_dout   (rom_b2_dout),
        .ram_dout_w (rom_b2_dout_w),
        .ram_dout_w2(rom_b2_dout_w2),  // #wideline
        .ram_busy   (rom_b2_busy),
        .b2_addr    (rom_b2_addr),
        .b2_din     (rom_b2_din),
        .b2_dout    (rom_b2_dout32),
        .b2_dout2   (rom_b2_dout32_2),  // #wideline
        .b2_dqm     (rom_b2_dqm),
        .b2_req     (rom_b2_req),
        .b2_we      (rom_b2_we),
        .b2_ack     (rom_b2_ack)
    );

    // wram_sdram never word-writes (ram_wword/ram_din16 tied off the same
    // way the old shared `ram_wword` mux already does for it above).
    // #126: cache ON for WRAM -- wram_sdram.v has no cache of its own, so this
    // is where the real win is (measured 15.00 -> 8.25 clk_sys sequential read).
    // #127: widened 1 -> 4 lines -- real game code bounces between a few
    // distinct addresses (a lookup table, a work buffer), and a one-line
    // cache loses everything on the first bounce back. sim/tb_wram_bank2.v's
    // K_RBOUNCE control (same RTL, only CACHE_LINES changed 1 vs 4): a
    // round-robin read across 4 non-aliasing words averaged 15.00 clk_sys at
    // CACHE_LINES=1 (all-miss, matches #126 exactly) and 6.04 at
    // CACHE_LINES=4 (near-all-hit after the first round). All existing
    // correctness benches (tb_bank2, tb_bank2_stream, tb_romload_bank2,
    // tb_wram_bank2 both WREL_LEGACY configs) still clean.
    pce_sdram_bank2_client #(.ENABLE_CACHE(1), .CACHE_LINES(4)) wram_client (
        .clk        (clk_sys),
        .rstn       (rst_cnt[17]),
        .ram_din16  (16'd0),
        .ram_wword  (1'b0),
        .ram_din    (wc_ram_din),
        .ram_req    (wc_ram_req),
        .ram_write  (wc_ram_write),
        .ram_addr   (wc_ram_addr),
        .ram_dout   (wram_b2_dout),
        .ram_dout_w (),   // wram_sdram has no ram_dout_w port -- unused
        .ram_dout_w2(),   // #wideline: WIDE_LINE=0 here, unused
        .ram_busy   (wram_b2_busy),
        .b2_addr    (wram_b2_addr),
        .b2_din     (wram_b2_din),
        .b2_dout    (wram_b2_dout32),
        .b2_dout2   (32'd0),  // #wideline: WIDE_LINE=0, tied off
        .b2_dqm     (wram_b2_dqm),
        .b2_req     (wram_b2_req),
        .b2_we      (wram_b2_we),
        .b2_ack     (wram_b2_ack)
    );

    // #31 round 22: the SD write-catcher's own dedicated adapter -- write-only
    // (ram_write tied 1), no cache (a mid-session reload is a one-shot
    // sequential write, never re-read through this port), no wide line
    // (WIDE_LINE=1 is a ROM-read-only burst feature). ram_dout/ram_dout_w/
    // ram_dout_w2/b2_dout/b2_dout2 are all real ports on this shared module
    // but meaningless for a write-only client -- left unconnected/tied 0,
    // same as wram_client's own ram_dout_w above.
    pce_sdram_bank2_client #(.ENABLE_CACHE(0), .WIDE_LINE(0)) sdcw_client (
        .clk        (clk_sys),
        .rstn       (rst_cnt[17]),
        .ram_din16  (16'd0),
        .ram_wword  (1'b0),
        .ram_din    (sdcw_ram_din),
        .ram_req    (sdcw_ram_req),
        .ram_write  (1'b1),
        .ram_addr   (sdcw_ram_addr),
        .ram_dout   (),
        .ram_dout_w (),
        .ram_dout_w2(),
        .ram_busy   (sdcw_ram_busy),
        .b2_addr    (sdcw_b2_addr),
        .b2_din     (sdcw_b2_din),
        .b2_dout    (32'd0),
        .b2_dout2   (32'd0),
        .b2_dqm     (sdcw_b2_dqm),
        .b2_req     (sdcw_b2_req),
        .b2_we      (),
        .b2_ack     (sdcw_b2_ack)
    );

    pce_sdram_bank2 #(
        .RAM_CLOCK_SPEED(86_400_000)   // #130 (2026-09-22): back to the 86.4 MHz golden rate --
                                        // #14's 129.6 MHz raise reverted in the same commit
                                        // (rtl/clocks_slow.v), see that file's own #130 header.
                                        // Refresh cadence is real-time-derived
                                        // (TICKS_PER_REFRESH), must track the actual clk_ram
                                        // rate or refresh fires at the wrong real-time
                                        // interval -- same class of mistake #125's refresh
                                        // regression cost this project once already. Only
                                        // feeds refresh_schedule's arithmetic; BANK_DELAY(10)/
                                        // BANK_WRITE_DELAY(12) below are untouched -- both
                                        // already massively over-provisioned at this rate
                                        // (docs/SDRAM_PORT.md #14 entry).
        // BANK_DELAY/BANK_WRITE_DELAY: module defaults (10/12), NOT
        // pcehero_sdtest2_top.v's BANK_WRITE_DELAY(28) diagnostic override --
        // that was an unconfirmed probe for a hypothesis the #112 root-cause
        // fix (auto-precharge bit 8->10) already falsified and superseded
        // (docs/SDRAM_PORT.md 2026-09-16).
    ) bank2 (
        .clk      (clk_ram),
        .reset_n  (sys_rst_n),
        .ready    (bank2_ready),

        .rom_addr (rom_b2_addr), .rom_din (rom_b2_din), .rom_dout (rom_b2_dout32),
        .rom_dout2(rom_b2_dout32_2),  // #wideline
        .rom_dqm  (rom_b2_dqm),  .rom_req (rom_b2_req), .rom_we  (rom_b2_we), .rom_ack(rom_b2_ack),

        // #31 round 22: bank 0's second client, arbitrated inside this
        // engine's own request latch (see this module's own sdcw_* port
        // comment) -- not a top-level mux.
        .sdcw_addr(sdcw_b2_addr), .sdcw_din(sdcw_b2_din), .sdcw_dqm(sdcw_b2_dqm),
        .sdcw_req (sdcw_b2_req),  .sdcw_ack(sdcw_b2_ack),

        .wram_addr(wram_b2_addr), .wram_din(wram_b2_din), .wram_dout(wram_b2_dout32),
        .wram_dqm (wram_b2_dqm),  .wram_req(wram_b2_req), .wram_we (wram_b2_we), .wram_ack(wram_b2_ack),

        .sd_data (IO_sdram_dq),
        .sd_addr (bank2_sd_addr),
        .sd_dqm  (bank2_sd_dqm),
        .sd_ba   (bank2_sd_ba),
        .sd_cke  (bank2_sd_cke),
        .sd_cs   (bank2_sd_cs),
        .sd_we   (bank2_sd_we),
        .sd_ras  (bank2_sd_ras),
        .sd_cas  (bank2_sd_cas),

        .dbg_sd_cmd(), .dbg_ras1_port(), .dbg_cas1_port(),
        .dbg_bankbusy0(), .dbg_bankbusy1(),
        .dbg_need_refresh_rom(), .dbg_need_refresh_wram(),
        .dbg_force_refresh_rom(), .dbg_force_refresh_wram(),
        .dbg_refresh_addr_rom(), .dbg_refresh_addr_wram(),
        .dbg_bank_row0(), .dbg_bank_row1(),
        .dbg_bank_rfsh0(), .dbg_bank_rfsh1(),

        // #130: real-hardware test of #121's IO_sdram_dq Setup-timing risk --
        // see the jcapture_probe instantiation below, which this build's
        // clk_ram-domain capture bus is built from.
        .dbg_sd_data_q   (b2_dbg_sd_data_q),
        .dbg_latch2_port (b2_dbg_latch2_port),
        .dbg_latch2_addr (b2_dbg_latch2_addr),
        .dbg_write_recent(b2_dbg_write_recent)
    );

end else begin : g_no_sdram_bank2
    assign bank2_ready   = 1'b0;
    assign bank2_sd_addr = 11'd0;
    assign bank2_sd_dqm  = 4'd0;
    assign bank2_sd_ba   = 2'd0;
    assign bank2_sd_cke  = 1'b0;
    assign bank2_sd_cs   = 1'b1;
    assign bank2_sd_we   = 1'b1;
    assign bank2_sd_ras  = 1'b1;
    assign bank2_sd_cas  = 1'b1;
    assign rom_b2_dout   = 8'h00;
    assign rom_b2_dout_w = 32'h0;
    assign rom_b2_busy   = 1'b0;
    assign wram_b2_dout  = 8'h00;
    assign wram_b2_busy  = 1'b0;
    // #31 round 22: the dedicated SD-write port only exists at
    // SDRAM_BANK2=1 -- tied 0 here means sdc_write_bridge_inst never sees
    // ram_busy and sdc_write_ack never fires, same "this path doesn't exist
    // at BANK2=0" contract rom_b2_busy/wram_b2_busy already document above.
    assign sdcw_ram_busy = 1'b0;
end
endgenerate

// #112: `mem_ready` and the physical SDRAM command/address pins, muxed
// between the two engines. Only one side is ever real per build --
// SDRAM_BANK2 is a build-time constant, so this collapses to a bare
// passthrough of `memory`'s own signals at 0 (bit-identical to before this
// ticket) and the tool prunes the other side entirely. IO_sdram_dq is NOT
// muxed here -- both engines already connect to it directly, above and in
// the generate block; safe because `memory` can never assert a write once
// ram_req/vram_write are forced 0.
assign mem_ready     = SDRAM_BANK2 ? bank2_ready   : ctrl_mem_ready;
assign O_sdram_clk   = SDRAM_BANK2 ? clk_ram_sdram : ctrl_O_sdram_clk;
assign O_sdram_cke   = SDRAM_BANK2 ? bank2_sd_cke  : ctrl_O_sdram_cke;
assign O_sdram_cs_n  = SDRAM_BANK2 ? bank2_sd_cs   : ctrl_O_sdram_cs_n;
assign O_sdram_cas_n = SDRAM_BANK2 ? bank2_sd_cas  : ctrl_O_sdram_cas_n;
assign O_sdram_ras_n = SDRAM_BANK2 ? bank2_sd_ras  : ctrl_O_sdram_ras_n;
assign O_sdram_wen_n = SDRAM_BANK2 ? bank2_sd_we   : ctrl_O_sdram_wen_n;
assign O_sdram_addr  = SDRAM_BANK2 ? bank2_sd_addr : ctrl_O_sdram_addr;
assign O_sdram_ba    = SDRAM_BANK2 ? bank2_sd_ba   : ctrl_O_sdram_ba;
assign O_sdram_dqm   = SDRAM_BANK2 ? bank2_sd_dqm  : ctrl_O_sdram_dqm;

// ---------------------------------------------------------------------------
// video path -- #106: CONSOLE-TIMED, DUAL-CLOCK. rtl/pce_scandoubler.v derives
// the whole output raster from the PC Engine's own VIDEO_CE/HS/VS/HBL/RGB and
// feeds a BARE DVI encoder (3x tmds_channel + serializer), bypassing
// hdl-util/hdmi's free-standing 480p generator -- which ran off the 27 MHz
// crystal, decoupled from the console, and was the vertical roll (rung-2 diff
// 2026-09-08). The scandoubler's line-buffer WRITE is on clk_sys; its read +
// raster + the encoder run on clk_pixel = clk_sys*2/3 = 28.125 MHz -- a
// separate net, frequency-locked to clk_sys, so no drift, and the encoder is
// OFF the clk_sys timing budget (v1 put it on clk_sys and blew the CPU->VDC-CE
// cone, build 2f330c6). Nothing here is ever reset. Sim: tb_pce_scandoubler.v.
// See docs/PORT_PLAN.md #106.
wire [9:0]  tmds_internal [2:0];
wire [23:0] sd_rgb;
wire        sd_de, sd_hsync, sd_vsync;

// #133: CRT-Lite vertical beam kernel in the doubler (rtl/crt_lite_px.v,
// vendored from CRTLiteTN by tools/vendor_crtlite.sh). OSD "Scanlines" = the
// companion's "S" bit, already on clk_pixel (fpga_companion_inst runs there).
// Costs no block RAM: the three kernel taps come from the doubler's own line
// block, now a 4-line ring read 36 bits wide. CRT_LITE = 0 ties it off.
localparam CRT_LITE = 1;
wire crt_en = (CRT_LITE != 0) && companion_system_scanlines;

pce_scandoubler #(
    // #110: pillarbox the content to 640 of the 720-wide DE window (40 px
    // black bars each side) instead of the default full-width fill. 720
    // active samples at the true BT.601 4:3 PAR (8/9) are square-pixel-
    // equivalent to 640 -- so this makes the picture correctly 4:3 even on
    // a sink that ignores our AVI InfoFrame's PAR hint (VIDEO_ID_CODE=2 in
    // pce_hdmi_di.v is "hint only": our actual raster (LINE=910 @
    // 28.125 MHz) does not match true CEA VIC-2 timing (858 @ 27 MHz), so a
    // strict sink has no compliant timing match to trust the hint against).
    // Arithmetic, docs/captures/aspect_ratio_110.md: Dennis's measured
    // lit-area ratio (1425x935 = 1.524) matches 720/480 = 1.500 (square-
    // pixel display of the current full-width fill) far closer than either
    // the raw VDC dot grid (352/240 = 1.467) or the true 4:3 target
    // (1.333) -- i.e. the sink is very likely displaying our output as
    // square pixels, not applying the declared PAR.
    .H_CONT_START (135),
    .H_CONT_W     (640)
) scandoubler (
    .clk_sys   (clk_sys),
    .ce        (o_video_ce),
    .r         (o_video_r),
    .g         (o_video_g),
    .b         (o_video_b),
    .hs        (o_video_hs),
    .vs        (o_video_vs),
    .hbl       (o_video_hbl),
    .vbl       (o_video_vbl),
    .dcc       (o_video_dcc),   // #28: dot-clock -> horizontal resample

    .clk_pixel (clk_pixel),
    .rgb       (sd_rgb),
    .de        (sd_de),
    .hsync     (sd_hsync),
    .vsync     (sd_vsync),
    .crt_en    (crt_en)       // #133: CRT-Lite beam kernel (OSD "Scanlines")
);

// #157 (Dennis 2026-09-30: "build it with the color bars"): until the first
// SD load, the picture is 8 vertical colour bars instead of black. Replaces
// sd_rgb BEFORE the OSD, so the F12 menu still draws on top. no_cart_hold is
// clk_sys (cart_loaded, set on sdc_load_done) -> 2-FF sync into clk_pixel;
// it is a quasi-static level (changes on a load or a #174 unload). idle_hx counts
// active pixels on the line (sd_de, 720 wide -- pce_scandoubler H_ACT_W),
// 90 per bar. 75% bars: white, yellow, cyan, green, magenta, red, blue, black.
// No block RAM.
reg  [1:0] idle_sync = 2'b00;
always @(posedge clk_pixel) idle_sync <= {idle_sync[0], no_cart_hold};
wire       idle_bars = idle_sync[1];

reg  [9:0] idle_hx = 10'd0;
always @(posedge clk_pixel) idle_hx <= sd_de ? idle_hx + 10'd1 : 10'd0;

reg  [2:0] idle_bar;
always @* begin
    if      (idle_hx <  10'd90)  idle_bar = 3'd0;
    else if (idle_hx < 10'd180)  idle_bar = 3'd1;
    else if (idle_hx < 10'd270)  idle_bar = 3'd2;
    else if (idle_hx < 10'd360)  idle_bar = 3'd3;
    else if (idle_hx < 10'd450)  idle_bar = 3'd4;
    else if (idle_hx < 10'd540)  idle_bar = 3'd5;
    else if (idle_hx < 10'd630)  idle_bar = 3'd6;
    else                         idle_bar = 3'd7;
end

// R = bars 0,1,4,5; G = bars 0-3; B = bars 0,2,4,6 -- 0xC0 = 75%
wire [7:0] idle_r = (idle_bar == 3'd0 || idle_bar == 3'd1 || idle_bar == 3'd4 || idle_bar == 3'd5) ? 8'hC0 : 8'h00;
wire [7:0] idle_g = (idle_bar <= 3'd3) ? 8'hC0 : 8'h00;
wire [7:0] idle_b = (idle_bar[0] == 1'b0 && idle_bar != 3'd7) ? 8'hC0 : 8'h00;
// #162: Colours, MiSTer's "P1OS,Colors,Original,Raw RGB" (TurboGrafx16.sv
// 827d45f l.110/565: status[28] ? {r,r,r[2:1]}.. : palette[{g,r,b}]). The OSD
// list writes sysctrl's "P" value (sys_ctrl.v system_pal, reset 0, unused by
// this core until now): 0 = Original, 1 = Raw RGB. Raw RGB is what sd_rgb
// already is -- the doubler replicates the 3 real bits per channel -- so its
// top 3 bits are the palette index. Not with CRT-Lite on: kernel pixels are
// blended levels, not an index, so Scanlines bypasses Colours (MiSTer applies
// its palette before any filter; ours would have to go inside the vendored
// kernel). companion_system_pal is a clk_pixel level (sysctrl runs there).
// Through the OSD the palette keeps its top 6 bits per channel.
wire [23:0] pal_rgb;
pce_colour_pal colour_pal (
    .grb ({sd_rgb[15:13], sd_rgb[23:21], sd_rgb[7:5]}),
    .q   (pal_rgb)
);
wire        colours_orig = ~companion_system_pal & ~crt_en;
wire [23:0] col_rgb = colours_orig ? pal_rgb : sd_rgb;
wire [23:0] pic_rgb = idle_bars ? {idle_r, idle_g, idle_b} : col_rgb;

// ---------------------------------------------------------------------------
// #34: HDMI AUDIO FRONT-END.  48 kHz clk_audio as a PHASE ACCUMULATOR, never an
// integer divide -- an integer divide runs the stream fast and sinks drop a
// chunk of audio every few seconds (NanoMig's note).  The sample word is
// latched ONE clk_pixel after the clk_audio edge: the hdmi packet path latches
// it on that edge, so updating it on the edge too races data against clock and
// the samples come out noisy.
//
// #119 (2026-09-14): THE "SIGNED-PCM TRAP" WAS WRONG -- CORRECTED. This
// project has carried "PSG output is two's complement; HDMI L-PCM wants
// OFFSET BINARY -- flip the sign bit" since early #34 work, sourced from
// NanoMig's tang_nano20k_top.sv COMMENT ("Convert signed two's complement ->
// offset binary: flip sign bit"). Audio finally reached HDMI this session
// (build 62) and came through "crazy loud.. super over loud", then -18 dB and
// -12 dB attenuation (builds 63/64) came back as "no sound at all" and
// "completely overblown distorted loud like before" -- a pattern that does
// not fit a plain gain problem (halving/quartering amplitude should not swing
// between silence and undiminished distortion). Re-read NanoMig's ACTUAL
// EXECUTED CODE, not its comment: `audio_reg[0] <= {scaled_audio_left[14],
// scaled_audio_left[14:0]};` -- that is sign-bit REPLICATION (14 repeated as
// the new MSB), i.e. plain sign-EXTENSION from 15 to 16 bits, NOT a flip
// (`~`). NanoMig's own comment describing its own code is wrong; its code is
// what actually ships and works. Cross-checked against the spec
// `audio_sample_packet.sv` itself cites (`See Section 5.3.4 ... IEC 60958
// frames`): IEC 60958 (S/PDIF) linear PCM samples are TWO'S COMPLEMENT --
// there is no offset-binary convention in that standard. Our `~o_psg_sl[15]`
// sign flip was flipping already-correct two's-complement audio into the
// wrong encoding on every sample -- exactly the kind of bug that reads as
// "loud and distorted" (a sign-bit XOR on real audio data produces sharp,
// broadband discontinuities, not a clean gain change) and explains why
// attenuating it never fixed the character, only the amplitude. **Fixed: no
// sign flip, o_psg_sl/sr pass through as the two's-complement values they
// already are.** Attenuation (builds 63/64) also reverted for this trial --
// one variable, per the source-ladder discipline: test whether removing the
// encoding bug alone accounts for "crazy loud" before deciding whether any
// separate gain trim is still needed on top. `aud_word_l`/`_r` reset value
// corrected too: two's-complement silence is `16'h0000`, not the offset-
// binary midscale `16'h8000` this file used to reset to.
localparam integer      AUD_ACC_W = 25;              // > clog2(clk_pixel + 48k)
// #105 (2026-09-14): clk_pixel is 28.8 MHz on this build (clk_sys back to 43.2,
// rtl/clocks_slow.v's #105 note), not 26.0 (#117b/39.0) or 28.125 (#104/42.1875).
// AUD_INC retuned to match so the audio sample rate stays ~48 kHz -- this and
// the VIDEO_RATE override below (pce_hdmi_di's ACR N/CTS math) both have to
// track clk_pixel's real rate every time it changes, or #34's audio (fixed and
// confirmed 2026-09-14) regresses silently -- wrong pitch here, wrong HDMI
// sink clock-regen target there.
localparam [AUD_ACC_W-1:0] AUD_INC = 25'd55924;      // round(48000 * 2**25 / 28_800_000)
                                                    // -- MSB of a 25-bit acc has
                                                    //    posedges at ~48 kHz
reg  [AUD_ACC_W-1:0] aud_acc    = {AUD_ACC_W{1'b0}};
reg                  clk_audio  = 1'b0;
reg                  aud_tick   = 1'b0;
reg  [15:0]          aud_word_l = 16'h0000;   // two's-complement zero = silence
reg  [15:0]          aud_word_r = 16'h0000;
always @(posedge clk_pixel) begin
    aud_acc   <= aud_acc + AUD_INC;
    clk_audio <= aud_acc[AUD_ACC_W-1];
    aud_tick  <= (clk_audio != aud_acc[AUD_ACC_W-1]);   // 1 clk_pixel after each edge
    if (aud_tick) begin
        aud_word_l <= o_psg_sl;
        aud_word_r <= o_psg_sr;
    end
end

// ---------------------------------------------------------------------------
// #32/F12 OSD: composites the FPGA-Companion overlay onto the scandoubler's
// own raster, same insertion point as the real working reference this was
// ported from -- MiSTeryNano's own src/tang/nano20k/video.v (fetched and
// read this session, not guessed): osd_u8g2 sits directly on the scandoubler
// output (their sd_r/sd_g/sd_b/sd_hs_n/sd_vs_n), clocked on clk_pixel, ahead
// of their HDMI encoder -- the exact same shape as this file's own
// scandoubler -> pce_hdmi_di handoff, just with osd_u8g2 spliced in between.
//
// Bit-depth note, checked not assumed: osd_u8g2.v's r_in/g_in/b_in are 6
// bits (that reference's own pipeline is 6-bit-native, e.g. VGA/LCD 666),
// but sd_rgb here is 8 bits/channel. Confirmed lossless to truncate for this
// specific source: rtl/pce_top_extram.vhd's own VIDEO_R/G/B ports are only
// 3 bits wide (real PC Engine hardware is a 3-3-3 RGB palette) -- whatever
// fills sd_rgb's low 5 bits is already just pce_scandoubler.v's own
// replication of those same 3 real bits, so keeping the top 6 of 8 loses
// nothing the source ever had. Reconstructed back to 8 bits the same way
// the rest of this pipeline already expands low-precision color (replicate
// the top bits into the low ones, not zero-pad, so black level and
// brightness don't shift when the OSD module is in the path).
//
// x_offset/y_offset, 2026-09-23: real hardware confirmed the overlay draws
// (a "square", Dennis) once the OSD-enable command actually reached it (see
// the menu-XML fix in source/fpga_companion/sys_ctrl.v) -- but garbled, and
// 0/0 was never more than a placeholder. Derived the same way the working
// reference derives its own (v9958_top.v's own comment: "Correction =
// [real visual center] - line/2"), from this project's own real raster
// constants rather than guessed:
//   hcnt resets HS_WIDTH (64, rtl/pce_scandoubler.v) clk_pixel ticks AFTER
//   the raw `ox` counter pce_hdmi_di.v's own H_ACT_LO/H_ACT_HI (95/815) are
//   measured against, so in hcnt-space active video runs 31..751. The
//   pillarboxed VISIBLE picture (rtl/pcehero_nano_top.v's own scandoubler
//   instance, H_CONT_START=135, H_CONT_W=640, measured in `ox`) sits at
//   hcnt 135-64=71 .. 71+640=711, centred at 391. Module default (no
//   offset) targets hcntL/2 -- hcntL is the measured total line period,
//   ~910 (pce_hdmi_di's own LINE parameter, which the scandoubler's raster
//   must already match for pce_hdmi_di's re-derivation to work at all) --
//   so default landing is ~455. x_offset = 391 - 455 = -64.
//   vcnt resets at vsync's own START (unlike hcnt, which resets at hsync's
//   END) -- osd_u8g2.v's own vcnt logic triggers on vs's falling edge, so
//   vcnt already aligns with pce_hdmi_di's V_ACT_START (38) with no pulse-
//   width subtraction needed. Active spans vcnt 38..518 (V_ACT_LINES=480),
//   centred at 278. Total frame lines not directly available from a single
//   named parameter here; assumed ~525 (standard NTSC total, consistent
//   with this project's own 480-line active window) for vcntL/2 ~263.
//   y_offset = 278 - 263 = +15.
// NOT independently hardware-verified pixel-exact -- both this project's
// own scandoubler and MSXnano-MiSTle's reference needed a real-hardware
// correction pass after their first analytical derivation (that project's
// own history: "previous offsets were derived from the wrong coordinate
// system... Horizontal is recomputed"). Treat this the same way: a real
// first estimate, not a guess, but still owed a check against the real
// picture -- report whether the square lands centred now, not just less
// garbled.
//
// REVERTED once already: flashed alongside richer menu content, together
// produced a black screen. Root cause found afterward and unrelated to
// either change: the menu-regeneration recipe was corrupting its own
// output (source/fpga_companion/make_menu_rom.sh's own header comment has
// the story) -- EVERY hex built that session was corrupted, including the
// one that first rendered (garbled) successfully. That's fixed and
// verified now (decompressed and read back clean). Retrying this offset
// alone, one variable at a time, against the now-genuinely-clean content --
// this exact value was never actually tested against uncorrupted content
// before.
//
// REGRESSION FOUND AND FIXED, 2026-09-23: `.reset` was `1'b0` here, copying
// the scandoubler/hdmi_di's own "clk_pixel path never reset" rule -- wrong
// for THIS module specifically. Their rule holds because neither has a
// register whose job is "start in a known off state"; osd_u8g2's `enabled`
// (module source, its own `if(reset) enabled <= 1'b0`) is exactly that, and
// with reset tied permanently low it never received that pulse at all --
// left to whatever the silicon powers up with, unverified, the same class
// of assumption this project has already been burned by once (S1's own
// initial-value history, RESUME_HERE.md). Real-hardware symptom this round,
// Dennis: "the game boots but i get artifacts after a few secs (lines on
// top and bottom and weird artifacts during the logo in demo mode)" --
// consistent with `enabled` powering up asserted, drawing the border/shadow
// rectangle from boot regardless of any real OSD command, worse over
// busier content. Fixed: `reset` now `~pll_locked` (`fpga_companion_inst`,
// just above, already uses the same signal safely). Does NOT reintroduce
// the pll_locked glitch hazard `sys_rst_n`'s own comment documents (~line
// 185) -- that hazard is specific to gating the CORE's reset counter, where
// a glitch restarts the whole boot sequence; here a glitch only re-forces
// `enabled` back to its safe default (hidden), never producing new garbage.
// SECOND REGRESSION ATTEMPT, 2026-09-23, REVERTED THE SAME SESSION: tried
// `.hs`/`.vs` inverted (`~sd_hsync`/`~sd_vsync`), reasoning that
// rtl/pce_scandoubler.v's port comment ("high in active, low during pulse")
// meant active-high while osd_u8g2 wants active-low. That reasoning was
// WRONG -- checked the actual pulse-generation RTL directly rather than
// trusting the comment's wording a second time: `h_pulse = (ox <
// HS_WIDTH)` (true during the pulse) then `hsync <= ~h_pulse` -- hsync is
// LOW during the pulse, HIGH otherwise, which IS already the standard
// active-low convention osd_u8g2 wants, fed in unmodified. Inverting it
// was backwards and caused a full black screen (no game image at all) --
// with the OSD's `enabled` now genuinely set (real companion traffic
// confirmed via the jcapture2 capture above), the wrong polarity broke
// `hcnt`/`vcnt` badly enough to corrupt the whole picture, not just hide a
// small overlay. Reverted to plain `sd_hsync`/`sd_vsync` -- the ORIGINAL
// wiring, which was correct all along; whatever stops the overlay itself
// from appearing is a separate question, still open.
wire [23:0] osd_rgb;
wire [5:0]  osd_r6, osd_g6, osd_b6;
osd_u8g2 osd_u8g2_inst (
    .clk   (clk_pixel),
    .reset (~pll_locked),

    .data_in_strobe (companion_osd_strobe),
    .data_in_start  (companion_osd_start),
    .data_in        (companion_osd_data),

    .hs (sd_hsync),
    .vs (sd_vsync),

    .x_offset (-12'sd64),
    .y_offset (10'sd15),

    .r_in (pic_rgb[23:18]),   // #157: idle colour bars before the first load
    .g_in (pic_rgb[15:10]),
    .b_in (pic_rgb[7:2]),

    .r_out (osd_r6),
    .g_out (osd_g6),
    .b_out (osd_b6)
);
assign osd_rgb = { osd_r6, osd_r6[5:4], osd_g6, osd_g6[5:4], osd_b6, osd_b6[5:4] };

// #31, 2026-09-23: real hardware finding needed -- is the OSD compositor
// (osd_u8g2_inst, a vendored file, no diagnostics added inside it per this
// project's own rule) stuck genuinely covering the picture right now,
// independent of anyone pressing F12? A boundary-only check, not a probe
// inside the vendored module: when `enabled` is really 0, osd_u8g2's own
// mux is an exact passthrough (`r_out = r_in` etc, its own source, ~line
// 60), so `osd_rgb` must be bit-identical to `sd_rgb` on every cycle --
// this project's own earlier bit-depth note already established sd_rgb's
// own low bits are already a replication of the same 3 real source bits
// osd_rgb reconstructs the same way, so this is an exact equality, not an
// approximation. Any real difference means the OSD is actively drawing
// SOMETHING over the picture at that instant.
// #162: compare against pic_rgb rebuilt from its top 6 bits -- with the
// Colours palette the low bits are no longer a replication of the top ones.
wire [23:0] pic_rgb6 = { pic_rgb[23:18], pic_rgb[23:22], pic_rgb[15:10], pic_rgb[15:14], pic_rgb[7:2], pic_rgb[7:6] };
wire       dbg_osd_diff = (osd_rgb != pic_rgb6);
reg        dbg_osd_diff_seen = 1'b0;
always @(posedge clk_pixel) if (dbg_osd_diff) dbg_osd_diff_seen <= 1'b1;

// ---------------------------------------------------------------------------
// #34: DATA-ISLAND LAYER.  rtl/pce_hdmi_di.v rebuilds a line-locked pixel
// position from the scandoubler's pipelined de/hsync/vsync and drives the three
// tmds_channel encoders with the full HDMI mode set + the TERC4 packet stream
// (stock hdl-util packet_picker / packet_assembler inside it).  Replaces the
// bare DVI `mode = de?1:0`.  tmds_internal[0]=Blue(+sync) [1]=Green [2]=Red;
// sd_rgb = {R[23:16],G[15:8],B[7:0]} so channel i takes bits [i*8+7:i*8].
wire [2:0]  di_mode;
wire [23:0] di_video;
wire [5:0]  di_control;
wire [11:0] di_island;
wire        dbg_hb0_acr_seen;     // #34 GAO round 19, clk_pixel domain
wire        dbg_hb0_audio_seen;

pce_hdmi_di #(
    .LINE(910), .H_ACT_LO(95), .H_ACT_HI(815),
    .V_ACT_START(38), .V_ACT_LINES(480),
    .DI_PACKETS(1),
    // #34: 1 = full data-island path (video guard/preamble + DI guard/preamble/
    // period + TERC4 packets + audio).  The DI_ENABLE=0 bisect (0xBA38) was clean
    // on the TV, so the pce_hdmi_di raster plumbing (rebuilt cx, hs_q/vs_q skew
    // fix, rgb_q alignment fix) is sound on silicon; the rung-2 diff vs
    // source/hdmi/hdmi.sv then found the DI-layer fault -- packet_enable fired 2
    // ticks past DI_PER_LO (H_ACT_HI=815 breaks hdl-util's mod-16 slot-marker
    // identity), desyncing packet_picker from packet_assembler.counter.  Fixed in
    // pce_hdmi_di.v (3773524).  This build re-enables the layer with the fix in.
    //
    // Tried DI_ENABLE=0 2026-09-16 (#112) to free BSRAM for a hang-diagnosis
    // capture -- reverted, put back to 1, because it didn't work: @build's
    // 659fcbe confirmed the whole packet_picker/psg/dprom-VT chain really
    // does sweep to dead logic (Register 4109->2893, Logic 7148->5130), but
    // BSRAM stayed exactly 46/46 -- that reduction landed in SSRAM (77->53),
    // a separate, non-scarce resource, not the one that's full. The "~8 for
    // the PSG volume table" line in the VRAM_BRAM budget comment above was
    // simply wrong (or describes a since-changed inference choice) -- the
    // real per-module breakdown (impl/gwsynthesis/*_syn_rsc.xml) says
    // g_vram_bram.vram0_bram 32, pce.CPU.CORE.MCODE (HuC6280 microcode!) 9,
    // VCE palette 1, VDC0.SAT 1, 2 sprite line buffers, scandoubler 1 --
    // both big consumers (VRAM, CPU microcode) are load-bearing for this
    // diagnostic to mean anything, so this specific lever is a dead end.
    .DI_ENABLE(1),
    // #105 (2026-09-14): 28_800_000.0 -- clk_pixel is really 28.8 MHz on this
    // build (clk_sys back to 43.2, rtl/clocks_slow.v's #105 note), not 26.0
    // (#117b/39.0) or 28.125 (#104/42.1875). This feeds the ACR N/CTS math
    // (audio_clock_regeneration_packet.sv) inside packet_picker; leaving it
    // stale would make the HDMI sink's audio clock regeneration target the
    // wrong rate even though clk_audio's own AUD_INC (above) is retuned too.
    .VIDEO_RATE(28_800_000.0), .AUDIO_RATE(48_000), .AUDIO_BIT_WIDTH(16),
    .VIDEO_ID_CODE(2)
) hdmi_di (
    .clk_pixel   (clk_pixel),
    .clk_audio   (clk_audio),
    .reset       (1'b0),                  // clk_pixel video path is never reset
                                          // (same rule as pce_scandoubler) --
                                          // FF/BSRAM power-up initial values only
    .rgb         (osd_rgb),
    .de          (sd_de),
    .hsync       (sd_hsync),
    .vsync       (sd_vsync),
    .audio_word_l(aud_word_l),
    .audio_word_r(aud_word_r),
    .aspect_16_9 (1'b0),                   // 4:3  (#109)
    .tmds_mode        (di_mode),
    .tmds_video_data  (di_video),
    .tmds_control_data(di_control),
    .tmds_island_data (di_island),
    .dbg_hb0_acr_seen  (dbg_hb0_acr_seen),
    .dbg_hb0_audio_seen(dbg_hb0_audio_seen)
);

tmds_channel #(.CN(0)) tmds0 (
    .clk_pixel(clk_pixel), .video_data(di_video[7:0]),
    .data_island_data(di_island[3:0]), .control_data(di_control[1:0]),
    .mode(di_mode), .tmds(tmds_internal[0])
);
tmds_channel #(.CN(1)) tmds1 (
    .clk_pixel(clk_pixel), .video_data(di_video[15:8]),
    .data_island_data(di_island[7:4]), .control_data(di_control[3:2]),
    .mode(di_mode), .tmds(tmds_internal[1])
);
tmds_channel #(.CN(2)) tmds2 (
    .clk_pixel(clk_pixel), .video_data(di_video[23:16]),
    .data_island_data(di_island[11:8]), .control_data(di_control[5:4]),
    .mode(di_mode), .tmds(tmds_internal[2])
);

// Power-on reset for the serialiser only. tmds_channel has no reset port and
// needs none. Not gated on pll_locked -- clk_pixel is derived from the core
// PLL now, and a glitching lock output can only cause a spurious reset, never
// prevent a real one.
reg [7:0] vrst_cnt = 0;
always @(posedge clk_pixel) begin
    if (!vrst_cnt[7]) vrst_cnt <= vrst_cnt + 1'b1;
end

// RESET SYNCHRONISER for the serialiser -- the recovery violation the timing
// report kept naming. vrst_cnt is clocked by clk_pixel; the serialiser's reset
// is used in the clk_pixel_x5 domain. Feeding it across directly lets the
// release edge land anywhere relative to the fast clock -- the flop can go
// metastable and different flops can leave reset in different cycles, which is
// how the same bitstream behaved differently each power-up. Two flops in the
// destination domain fix it: the assert edge stays immediate, only the RELEASE
// is synchronised. Marked so the tool does not merge or retime them.
(* syn_preserve = 1 *) reg vrst_sync1 = 1'b0;
(* syn_preserve = 1 *) reg vrst_sync2 = 1'b0;
always @(posedge clk_pixel_x5) begin
    vrst_sync1 <= vrst_cnt[7];
    vrst_sync2 <= vrst_sync1;
end
wire ser_reset = ~vrst_sync2;

wire [2:0] tmds;
serializer #(.NUM_CHANNELS(3), .VIDEO_RATE(0)) serializer_inst (
    .clk_pixel     (clk_pixel),
    .clk_pixel_x5  (clk_pixel_x5),
    .reset         (ser_reset),
    .tmds_internal (tmds_internal),
    .tmds          (tmds),
    .tmds_clock    ()
);

ELVDS_OBUF tmds_bufds [3:0] (
    .I  ({clk_pixel, tmds}),
    .O  ({tmds_clk_p, tmds_data_p}),
    .OB ({tmds_clk_n, tmds_data_n})
);

// ---------------------------------------------------------------------------
// LEDs. **Note the ordering**: led[0] is the pin FURTHEST from the USB-C
// connector, and led[5] the nearest. Counting from the USB-C end -- which is
// how the board is actually read -- the index runs backwards. Established on
// CoreSwitch and got written down wrongly here first time.
//
//   from USB-C | signal | meaning
//   -----------|--------|--------------------------------------------------
//        0     | led[5] | loading the ROM from flash (should go out)
//        1     | led[4] | flash read good (STICKY -- survives restarts)
//        2     | led[3] | out of reset
//        3     | led[2] | SDRAM kept the ROM (STICKY -- survives restarts)
//        4     | led[1] | CPU FETCH ACTIVITY -- blinking = executing, steady = frozen.
//              |        | A level, not a toggle: readable without catching a blink.
//        5     | led[0] | HEARTBEAT ~1.3 Hz -- steady means the FPGA never restarts, ~60 Hz
//
// So the two that should be seen blinking are the two FURTHEST from USB-C.
// led[1] is the meaningful one: led[0] only says the display is running,
// led[1] says the PC Engine is.
// (Removed with #106: the hdmi_tick / src_tick / src_div LED-rate diagnostic.
// It read hdl-util/hdmi's cx/cy counter, which no longer exists -- the
// scandoubler's raster is console-timed. The LEDs it fed are all forced OFF.)

// ---------------------------------------------------------------------------
// Sticky progress, and a reload counter.
//
// The loader turned out to be LOOPING -- copying, verifying, then starting
// again -- which made the LEDs unreadable: they showed instantaneous state, so
// `loading` and `sdram_ok` appeared lit at the same time even though they are
// set in the same line of code.
//
// These registers have NO reset, so they survive whatever is restarting the
// loader and report the furthest point ever reached rather than where it
// happens to be. `reloads` counts restarts directly, which is the measurement
// that was missing.
reg sticky_rom_ok   = 0;
reg sticky_sdram_ok = 0;
reg sticky_loaded   = 0;
reg sticky_mem_rdy  = 0;
reg loading_d       = 0;
reg [3:0] reloads   = 0;

always @(posedge clk_sys) begin
    loading_d <= loading;
    if (rom_ok)             sticky_rom_ok   <= 1'b1;
    if (sdram_ok)           sticky_sdram_ok <= 1'b1;
    if (!loading)           sticky_loaded   <= 1'b1;
    if (mem_ready)          sticky_mem_rdy  <= 1'b1;
    if (loading & ~loading_d) reloads <= reloads + 1'b1;   // a restart
end

// A heartbeat that NOTHING in this design can reset or stall.
//
// After the PLL-lock fix, rst_cnt is a free-running counter with no reset: it
// counts once to its limit and latches high forever. Nothing in the logic can
// pull it back down. Yet `loading` still cycles, and `loading` only returns
// high in rom_loader's reset branch.
//
// The remaining explanation is that the FPGA itself is reconfiguring rather
// than the logic resetting -- which would reinitialise every register,
// including the sticky bits and rst_cnt, and would look exactly like this.
//
// This counter starts at power-up and is never cleared, so bit 24 gives a
// steady ~1.3 Hz at 43.2 MHz. **Steady blink = the FPGA is running
// continuously and the fault is in the logic. Stuttering or irregular = the
// FPGA is restarting**, and nothing in the RTL can fix that.
reg [24:0] heartbeat = 0;
reg        gao_keep  = 0;   // GAO-tap keep sink; XOR driven far below
always @(posedge clk_sys) heartbeat <= heartbeat + 1'b1 + {24'd0, gao_keep};  // +gao_keep keeps the GAO taps alive (real fanout)

// **MINIMAL BUILD. Almost no instrumentation.**
//
// The previous build failed timing at 42.789 MHz against a 43.2 constraint,
// with the violation landing on CPU/CORE/MCODE -> VDC0/CPUWR_PEND -- the exact
// CPU-to-VDC write path under investigation. Earlier builds ran at 47.2 MHz.
// Seventeen-plus debug ports threaded through huc6270 and pce_top are the main
// thing added since, so the instrumentation is a candidate for having caused
// the violation it was measuring.
//
// So: every DBG port removed, and two LEDs kept.
//
//   6th (led[0])  heartbeat -- the build is alive and is this one
//   4th (led[2])  VRAM written -- the game got as far as drawing
//
// **The screen is the real measurement.** This build exists to answer one
// question: does the machine work when we are not perturbing it?

// ---------------------------------------------------------------------------
// **LOADER CHAIN DIAGNOSTIC -- 2026-08-30. THE LED MEANINGS HAVE CHANGED.**
//
// Hardware read of the first build_nano.tcl flash: bars on screen, LED 6
// blinking, EVERYTHING ELSE DARK.
//
// Bars mean the display path, clocks and HDMI are all healthy -- that is what
// they are there for. LED 5 dark was the informative one: it was
// `vec_lo_seen & vec_hi_seen`, so the CPU never fetched its reset vector AT
// ALL. Not a wrong byte -- nothing happened. The core was never released,
// which means `loading` never dropped, which means rom_loader stalled.
//
// So the fault is in the new loader-to-controller handshake, and the way to
// find it is one LED per link in that chain rather than another theory. Rule
// minus-one: a diagnostic directly on the signal, not a guess.
//
// Reading them IN ORDER walks the chain and the first dark one is the stall:
//
//   5 dark -> pce_sdram_ctrl never reported mem_ready. sdram.sv's init did not
//             finish, or bus_reset_n never released. Nothing downstream can
//             work and nothing downstream means anything.
//   4 dark -> flash never returned the ROM's first byte. The SPI side, which
//             is UNCHANGED from the working build -- so if this is dark the
//             problem is upstream of the memory work entirely.
//   3 dark -> the VRAM clear pass never completed. It holds vram_write high
//             throughout, and the chipset port has absolute priority in
//             sdram.sv, so a clear that never ends starves the CPU port
//             forever. **This is the prime suspect.**
//   2 LIT  -> still loading. Inverted deliberately: this is the one that was
//             true on the failing board, so make it the one that lights.
//   1 dark -> the verify read did not match. Reached the end but the data was
//             wrong.
//
// 5,4,3 lit + 2 dark + 1 lit is a healthy load, and would mean the stall is
// after the loader rather than inside it.
//
// The reset-vector bits below are retired for this build -- they answer a
// question that cannot arise while the core is still held in reset.
//
// ---------------------------------------------------------------------------
// RESET VECTOR CHECK
//
// MAX_AR reads $13 -- a COMPLETE VDC init -- on about 30% of boots, and 0 on
// the rest. Not partial corruption: the CPU either runs the whole
// initialisation or never writes one register. An all-or-nothing fork that
// early points at the first fetches after reset.
//
// At reset the HuC6280 sets MPR7 = $00, so logical $E000-$FFFF maps to
// physical $000000-$001FFF and the reset vector is read from $001FFE/$001FFF.
// R-Type II holds 27 e1 there, i.e. $E127. If those bytes come back wrong the
// CPU starts executing somewhere arbitrary, which is exactly a 70/30 fork.
//
// This watches the CPU's OWN fetches rather than the ROM in memory: if the
// image is intact but the fetch path serves the wrong byte at reset -- a race
// between reset release and the loader's line cache -- a memory checksum would
// read clean and miss it entirely.
reg vec_lo_seen = 0, vec_hi_seen = 0;
reg vec_lo_bad  = 0, vec_hi_bad  = 0;
// **Gated on `rom_hit`, not just `rom_rdy`.** `rom_rdy` stays high while the
// cache holds a DIFFERENT line, so `rom_do` is then another address's byte and
// a checker sampling on `rom_rdy` alone reports corruption that is not there.
// That happened on this project and the reading was retracted; `rom_hit` exists
// because of it.
always @(posedge clk_sys) begin
    if (!loading && rom_rdy && rom_hit && o_rom_rd) begin
        if (o_rom_a[21:0] == 22'h001FFE) begin
            vec_lo_seen <= 1'b1;
            if (rom_do != 8'h27) vec_lo_bad <= 1'b1;
        end
        if (o_rom_a[21:0] == 22'h001FFF) begin
            vec_hi_seen <= 1'b1;
            if (rom_do != 8'hE1) vec_hi_bad <= 1'b1;
        end
    end
end

// Did the loader run more than once? sys_rst_n latches high and never clears,
// so a second load means the FPGA reconfigured -- which would also explain a
// MAX_AR bit appearing to blink, since MAX_AR is a running maximum that no
// logic reset can clear.
reg ldr_done = 0, ldr_again = 0;
always @(posedge clk_sys) begin
    if (!loading) ldr_done <= 1'b1;
    else if (ldr_done) ldr_again <= 1'b1;
end

// Full VDC init on THIS boot -- correlates the diagnosis with the outcome on
// the same power-up instead of across different ones.
// full_init removed with the VDC diagnostics, 2026-09-01.

// **LOADER CHAIN, take two. I should have built this last round.**
//
// Reading with the previous map: 6 blinking, 5 lit (mem_ready), rest dark. And
// I had documented LED 4 backwards -- `assign led[2] = loading` with active-low
// LEDs means DARK = still loading, not lit. The signal was right, my note was
// inverted. So the honest reading was: controller ready, loader still stuck.
//
// Two guesses, two builds, both wrong. Stop guessing. This counts writes that
// actually COMPLETE, which is the one thing no previous build has measured.
reg [16:0] wr_done_cnt = 0;
reg        ram_busy_d  = 0;
always @(posedge clk_sys) begin
    ram_busy_d <= ram_busy;
    // A completed access is a falling edge of ram_busy. Counting requests
    // would prove nothing -- rom_loader can assert ram_req forever into a
    // controller that never answers, which is exactly the failure suspected.
    if (loading && ram_busy_d && !ram_busy && !wr_done_cnt[16])
        wr_done_cnt <= wr_done_cnt + 1'b1;
end

// ---------------------------------------------------------------------------
// **LOADER STATE, SHOWN DIRECTLY. LED MEANINGS CHANGED AGAIN.**
//
// LED 1 is the lamp NEAREST the USB-C connector (`led[5]`); LED 6 is the one
// FURTHEST from it (`led[0]`, the heartbeat). Stated here because a previous
// message got it backwards, which is exactly how a reading gets wasted.
//
// Reading of the counter build: 6 blinking, 5 lit, 3 lit, rest dark.
//
// **The apparent contradiction in that reading was my instrument, not the
// board.** `wr_done_cnt` saturates at 65536 = 1_0000_0000_0000_0000, and I
// displayed bit 4 AND bit 16 of the same counter -- so at saturation bit 16 is
// set and bit 4 is clear. "Fewer than 16" and "at least 65536" were the same
// number. Showing two bits of one saturating counter as if they were
// independent thresholds is a instrument-design fault, and it nearly sent the
// search the wrong way.
//
// What the reading actually says, and it is good news:
//
//   * flash works -- rom_ok was set
//   * **at least 65536 memory accesses COMPLETED**, so the ram_busy handshake
//     works. My prediction that it never moved data at all was wrong.
//   * the verify was never reached, and `loading` never dropped
//
// So the copy runs and then stops. The newest code in that path is the
// throwaway read added for the bus turnaround -- S_DUMMY, S_DUMMYW, S_VERIFY --
// so `DUMMY_READ` is back to 0 above, and this build shows the loader's state
// directly rather than inferring it from downstream flags.
//
//   LEDs 5,4,3,2 are the state as a 4-bit binary number, **LED 5 the most
//   significant**. LED 1 dark still means loading.
//
//     0  S_START    waiting for mem_ready, then for the flash reader
//     1  S_COPY     waiting for a byte from flash
//     2  S_WRITE    pushing a byte into SDRAM      <- stuck here = write side
//     3  S_WRDONE   releasing the request          <- stuck here = ram_busy never falls
//     4  S_RUN      **serving the CPU. The loader is DONE.**
//     5  S_FETCH    fetching a cache line
//     6  S_FETCHED  completing a fetch
//     7  S_VERIFY   reading address 0 back         <- stuck here = the verify handshake
//     8  S_DUMMY    the throwaway read             <- should not occur now
//     9  S_DUMMYW   one cycle of separation        <- should not occur now
//
// **State 4 with LED 1 lit is success.** Anything else names the exact step,
// which is what three rounds of guessing failed to do.
//
assign led[0] = ~heartbeat[24];   // marker
// his LED 5 -- SELF-CHECK: did the CPU fetch the reset vector at all?
// **An unambiguous SUCCESS lamp, because a binary number across lamps is a bad
// instrument.** LED 4 lit was misread as "state 4" when it is the value-4 BIT;
// state 4 is LED 4 alone and state 5 is LED 4 + LED 2, one lamp apart. Rule 4
// says prefer levels; a number needing mental arithmetic is not a level.
//
// This counts CPU fetches that COMPLETE. Lit means the machine is genuinely
// running, with no decoding at all. States never exceed 7, so bit 3 of the
// state was carrying nothing anyway.
reg [8:0] cpu_fetch_cnt = 0;
always @(posedge clk_sys) begin
    if (!loading && ldr_state == 4'd6 && !cpu_fetch_cnt[8])
        cpu_fetch_cnt <= cpu_fetch_cnt + 1'b1;
end

// **IS THE MACHINE ACTUALLY SWITCHED ON?**
//
// Eleven builds and nothing has ever measured this. Every conclusion about the
// CPU has been inferred from something downstream -- whether it fetched, whether
// it wrote a register -- and all of that is meaningless if the core is still
// held in reset. Rule minus-two: measure the signal, not its consequences.
//
// `reset_n = sys_rst_n & ~loading & ~vram_clearing`, and `vram_clearing` now
// runs AFTER loading (gated on `~loading`, which was the fix for the CPU
// starvation). So the clear is the newest thing standing between the loader
// finishing and the CPU starting, and it is unmeasured.
//
// Sticky, because the question is "did this EVER happen" -- a level would only
// show the instant it is read.
reg core_ran = 0;
always @(posedge clk_sys) if (reset_n) core_ran <= 1'b1;

// And whether the clear finishes at all. Its counter should reach 32768 in
// ~6-12 ms -- one step per `mem_sync_tick`, which the controller's failsafe
// keeps pulsing while the core (and VIDEO_CE) is in reset. If this stays dark
// the clear is stalled and the core can never be released.
// `clear_done` is now pce_reset_seq's own output (#112), declared above.

// **CONTROLLER state, not the loader's.** The loader is stuck in S_VERIFY --
// established on hardware -- and that verify is the FIRST READ this controller
// has ever done. Everything before it was writes. So look inside the read path.
//
//   0 C_IDLE   waiting for a request
//   1 C_WR     a write in flight
//   2 C_RD0    **first half of a 32-bit read**
//   3 C_RD1    **second half**
//   4 C_DONE   data valid, waiting for ram_req to drop
//
// Stuck at 2 means the first access never acks. Stuck at 3 means the first
// acked and the second never did -- which would indict holding p2_cs high
// across both. Stuck at 4 means rom_loader never dropped ram_req: a mutual
// deadlock, and the shape this project has hit twice before.
// **ACTIVITY, NOT A VALUE. Rule 1, and rule 4.**
//
// The previous build asked whether LEDs 5/4/3 were "flickering". They are not
// judgeable by eye -- this project's own rule says a bit toggling fast reads as
// lit whether it fired once or a thousand times -- so the reading could not
// distinguish "stuck in C_RD1" from "cycling through C_RD1 too fast to see".
// Asking a human to resolve that was the instrument's fault, not the reader's.
//
// So count what COMPLETES. `mem_done` pulses once per finished CPU-port
// transaction; 256 of them is a level that cannot be misread, and a running
// CPU passes it in well under a millisecond.
reg [8:0] mem_done_cnt = 0;
reg       cst_d = 0;
always @(posedge clk_sys) begin
    cst_d <= (mem_cstate == 3'd4);          // C_DONE
    if ((mem_cstate == 3'd4) && !cst_d && !mem_done_cnt[8])
        mem_done_cnt <= mem_done_cnt + 1'b1;
end

// **Bars on screen but no picture. Two very different causes, and nothing
// currently distinguishes them:**
//
//   1. the game runs fine and the VIDEO path is wrong -- the named suspect, the
//      VDC's address captured a dot late from a clk_sys register
//   2. the game does not run correctly at all -- memory delivers data, but the
//      wrong data, so the CPU executes rubbish
//
// `MAX_AR` is the measure this project already had for exactly that split: the
// highest VDC register the game ever writes with real data. `$13` means a
// COMPLETE initialisation through the DMA registers, which only happens if the
// CPU executed the boot code correctly.
//
// Named for what it measures, not what it implies -- `$13` is the highest
// register written, and rule 14's caveat applies: it does not prove `$05` was
// among them.
// **IS THE CPU GETTING THE RIGHT BYTES?**
//
// The single-access read did not fix it: LEDs 2 and 3 lit, 4 and 5 dark --
// memory completes accesses, the core runs, and the game still never finishes
// its VDC init. So the hand-rolled 32-bit assembly was NOT the bug, and the
// read path stops being the suspect.
//
// The direct question is whether the CPU receives correct data at all. R-Type
// II holds `27 E1` at $001FFE/$001FFF, and at reset MPR7 = $00 maps the vector
// fetch there, so watching the CPU's OWN fetches against known values answers
// it outright -- no inference from downstream behaviour.
//
// LED 5 is the self-check and MUST be lit for LEDs 4 and 3 to mean anything:
// if the vector was never fetched, "not wrong" and "never looked" are the same
// darkness. Rule 11.
// **THE ROM IS CORRECT AT THE START. IS IT CORRECT ANYWHERE ELSE?**
//
// Reading: LED 1 flashed then went dark (the loader ran and completed), LED 5
// lit (both vector bytes fetched -- self-check passed), LEDs 4 and 3 DARK. So
// $001FFE and $001FFF came back as $27 and $E1, exactly right.
//
// **The CPU is being fed correct data.** That clears the read path of
// corruption and it clears the data in SDRAM -- but only at ONE address, in the
// first 8 KB of a 256 KB ROM. A copy that lands correctly at the start and
// wrongly higher up looks precisely like this.
//
// So spread the check across the whole image. These four bytes are known from
// the ROM file and span all four 64 KB quarters:
//
//     $000000 = $62   $001FFE = $27   $010000 = $CE   $020000 = $E0
//
// `mism_00` is the self-check: address 0 is fetched on essentially every boot,
// so if that bit never has the chance to set, none of the others mean anything
// either. All four gated on `rom_hit`, for the reason recorded above.
// **EXECUTION COVERAGE. Which parts of the ROM does the CPU actually read?**
//
// Reading of the corruption map: every lamp dark, LED 1 dark too.
//
// **Half that reading was void and it was my instrument's fault.** `mism_10`
// and `mism_20` only set if the CPU FETCHES $010000 and $020000 -- I gave them
// no "seen" bit, so dark meant "correct OR never fetched". Two causes, one
// darkness, which is precisely rule 11. `$001FFE` is trustworthy because the
// previous build separately proved the CPU fetches it; the upper two are not.
//
// And LED 1 said why: the CPU never fetched above 128 KB at all. So those two
// addresses were almost certainly never read.
//
// What is actually wanted is the coverage itself. `bank_or` is a sticky OR of
// `rom_a[17:13]` across every fetch, so these five lamps say which address bits
// the CPU has EVER driven -- a map of how far through the ROM it gets.
//
//   all dark            -> the CPU has only ever fetched inside the first 8 KB
//   some lit            -> it reaches those regions
//   pattern over boots  -> compare against a good boot on the old build
//
// Self-checking by construction: a CPU that fetches nothing at all also reads
// all-dark, but LED 6 blinking plus the earlier vector-fetch proof already
// establish that it fetches. And rom_a[12:0] is not covered, so "all dark" means
// the first 8 KB, not "nothing".
// **HOW FAR DOES THE VDC INIT ACTUALLY GET?**
//
// Coverage reading: every lamp dark. **The CPU only ever executes inside the
// first 8 KB** -- rom_a[17:13] never non-zero. Predicted, so the working
// assumption holds.
//
// That matters because the OLD build's notes say the opposite: "the CPU boots,
// ranges across the whole ROM, configures the VDC". Same correct reset vector,
// same correct data, and ours stops far earlier.
//
// `MAX_AR` is the highest VDC register the game has ever written with real
// data, and it characterised this whole boot in one reading before: `$13` is a
// complete init through the DMA registers, `0` means not one register ever took
// data. Five bits, five lamps, read as a binary number with LED 5 most
// significant.
//
//   0        no register ever written with data -- the CPU never gets there
//   1-2      MAWR/MARR/VWR only: VRAM access, no configuration at all
//   5        reached CR ($05), which is where the game enables vblank
//   $08-13   scroll and DMA registers: init got a long way
//   $13      COMPLETE
//
// Self-checking by construction, per rule 16e: all-dark is `MAX_AR = 0`, which
// is a RESULT and not an absence -- an earlier build separately proved the VDC
// does see CPU register writes, so zero here means the game never writes one
// with data, not that nothing was looked at.
//
// Named for what it measures, not what it implies: it is the HIGHEST register
// written and does not prove `$05` was among them. Rule 14's caveat.
// **WHERE IN THE FIRST 8 KB DOES IT STOP?**
//
// `MAX_AR` read 0: the game never writes a single VDC register with data. With
// the coverage map all-dark, the picture is stable -- the CPU starts correctly,
// stays inside the first 8 KB, and configures nothing.
//
// **But "under 8 KB" may not mean "got nowhere".** The OLD build's recorded end
// state is the game spinning at `$0233` waiting for a vblank interrupt that
// never fires -- and `$0233` is inside the first 8 KB. So this reading is also
// consistent with the game booting correctly and stopping exactly where the old
// build stops, which would make this not a memory fault at all.
//
// Nothing so far can separate those, because the coverage map's resolution is
// 8 KB. So: the highest `rom_a[12:8]` ever fetched -- the furthest 256-byte page
// reached inside the first 8 KB, as a 5-bit number, LED 5 most significant.
//
//    1   -> only $0100-$01FF. The reset entry at $E127 -> $0127 and no further
//    2   -> reached $0200-$02FF. **That is where $0233's spin loop lives**
//    3+  -> got past the loop into real initialisation
//
// A running maximum, so it cannot go down, and it is a value not a predicate --
// rule 3: display a value before testing predicates about it.
// **VOID ON THE FIRST TRY, AND MY MISTAKE.** The reset vector is at $001FFE,
// which is page $1F = 31 -- the very TOP of the first 8 KB. So the CPU's first
// ever fetch saturated the maximum and every lamp lit, meaning only "it fetched
// its reset vector", which three earlier builds had already proven.
//
// Rule 11, third time today: an instrument whose reading is dominated by an
// event that always happens. I had written $001FFE into two previous builds and
// still did not see it.
//
// **Page 31 is now excluded.** The boot code lives at $0127 and the spin loop at
// $0233, so nothing we care about is in the vector page, and excluding it makes
// the maximum reflect executed CODE rather than the vector fetch.
//
// Self-check, and it is real this time: a reading of 0 would mean the CPU
// fetched nothing below $1F00 at all, which contradicts the separately proven
// execution -- so 0 indicts the instrument, and any non-zero value is a genuine
// measurement of how far the boot got.
// **Build 26 maps the boot, from the docs and the working original.**
//
// Two things settled the plan, and neither was reasoning about our own RTL.
//
// memory_ctrl -- the controller in the build that PUTS A PICTURE ON SCREEN --
// does masked single-byte writes for every ROM byte: replicate across all four
// lanes, unmask one with sdram_addr[1:0]. So byte-masked writing works on this
// chip with this ROM, and "the mask never landed" is dead. That makes the block
// checksum the prime suspect rather than the memory.
//
// The HuC62 Tech Notes give the standard boot: init, zero the vsync counters,
// then "wait in the loop until vsync_count is incremented in vsync_handle".
// A program that runs a lot of code, stops, never touches video, and does it
// identically every power-up is the exact shape of a machine waiting for a
// VSYNC interrupt that never arrives.
//
// Five independent yes/no facts, no counters, nothing that can saturate:
//   LED 5  byte 0 reads back as $62      -- self-check; should be LIT
//   LED 4  the VDC ever raised its IRQ   -- is the heartbeat being sent?
//   LED 3  the CPU ever took it          -- did it arrive?
//   LED 2  the CPU ever wrote the VDC    -- did it get past the wait?
//   LED 1  the CPU ever left the 8 KB    -- did it reach the game?
//
// LED 5 dark means memory is real after all, and 4-1 do not matter yet.
// LED 5 lit and 4-3-2-1 dark is the doc's hypothesis confirmed.
// All five dark means the loader never released the core. Void.
//
// **Build 25 asks whether build 24 measured or imagined it.**
//
// Build 24 read: LED 4 lit, LEDs 3-2-1 dark -- block 0 of 8 failed. But the
// scan's first read follows a 262144-byte write burst, and that read is the
// documented-unreliable turnaround read. It lands in block 0. So "block 0 is
// corrupt" and "the first read lied" produce an identical reading.
//
// Pass 2 separates them: same scan, run again, with no write before it.
//
// LED 5 lit, 4-3-2-1 dark: pass 2 clean -> build 24 measured its own artefact,
// the ROM is intact, and the fault is entirely in the core.
// LED 5 dark, count = 1: one block really is corrupt, and pass 1 named it as 0.
// LED 5 dark, count = 8: the whole copy is wrong, which is a different bug.
// ALL FIVE DARK: the scan never finished. Void, as three instruments before it.
//
// **Build 24 reads the ROM, not the CPU.**
//
// max_page answered: 17. The processor ranges across the whole reset bank, so
// "it dies immediately" was wrong and the question is no longer where it stops.
// It is whether the bytes it is executing are the game's bytes -- two of
// 262144 have ever been checked.
//
// LED 5 lit and LED 4 dark: the whole image survived. Then the ROM is innocent
// and the fault is in the core.
// LED 4 lit and LED 5 dark: a block is corrupt; LEDs 3-2-1 number it, 0 to 7,
// each block 32 KB.
// Both lit, or both dark: the verify never ran. The reading is void -- as three
// instruments before it were -- and nothing about the ROM has been shown.
reg [4:0] max_page = 0;
always @(posedge clk_sys) begin
    if (!loading && o_rom_rd && o_rom_a[21:13] == 9'd0
        && o_rom_a[12:8] != 5'd31 && o_rom_a[12:8] > max_page)
        max_page <= o_rom_a[12:8];
end

// **LIT = STILL LOADING. DARK = RELEASED.** `led[n] = ~signal` means lit
// signals TRUE, and `loading` is true WHILE it loads. I wrote the reading guide
// backwards and read the board wrong for a minute -- third time in this project.
// **Build 30: the boot map, with the ROM proof folded into it.**
//
// Build 29 read loading=false, state 6 (S_FETCHED): the copy completes and the
// core runs. Bars on the monitor, no game.
//
// Removing FULL_VERIFY also removed the proof that the ROM is correct. LED 5
// buys it back for a few gates: the HuC6280 manual puts the reset vector at
// physical $001FFE/$001FFF, this ROM holds 27 E1 there, and reset_vec_ok fires
// only when the CPU FETCHES $001FFE and the byte coming back is $27 -- the
// whole path, CPU through line cache through adapter through SDRAM, at a known
// address with a known value.
//
// The manual also names a gate worth remembering: "the Interrupt Disable (I) is
// set when the system is reset". Nothing can be taken until the game runs CLI,
// so the chain is: map memory -> configure the VDC -> enable its interrupt ->
// CLI -> wait for VSYNC. The Tech Notes' vsync_wait_loop is the LAST step, and
// o_max_ar = 0 puts us earlier than that.
//
//   LED 5  reset vector fetched and correct  -- self-check, MUST be lit
//   LED 4  a VDC register was ever written   -- did it configure video?
//   LED 3  the CPU left the reset bank       -- did it reach the game?
//   LED 2  the VDC ever raised its IRQ       -- is the heartbeat sent?
//   LED 1  the CPU ever took the IRQ1 vector -- did it arrive and clear I?
//
// LED 5 dark: the ROM is still wrong, and LEDs 4-1 mean nothing.
// LED 5 lit, 4-1 dark: the ROM is good and the game stops before touching video.

// **Build 33 reports the VALUE, not a verdict -- the rule I wrote and then
// did not follow.**
//
// Proven elsewhere, so none of it is in question here: the flash holds the game
// byte-for-byte (dumped and compared), and the ROM path moves 262144/262144
// bytes exactly in simulation, with and without the VDC contending for slots.
// Yet LED 5 stayed dark on silicon in builds 31 and 32.
//
// The one component nothing has ever tested is the instrument. reset_vec_ok has
// been dark in EVERY build it has existed in, and I read that as evidence about
// the ROM. A bit that has never once read true is an assumption, not a
// measurement.
//
// So: turn the loader's single read of address 0 back on and show the byte.
// Address 0 of this ROM is $62.
//
//   LED 5  the verify read COMPLETED  -- the self-check build 26 lacked
//   LEDs 4-3-2-1  bits 7..4 of the byte that actually came back
//
// $62 -> 0110 -> LEDs 3 and 2 lit, 4 and 1 dark. Memory is fine and the CPU-side
//   instrument was the liar.
// $00 -> all dark -> nothing was ever written there.
// $FF -> all lit  -> floating bus.
// anything else names its own failure mode.
// LED 5 dark -> the read never completed; LEDs 4-1 mean nothing.
// **LED 5 IS HARDWIRED ON. It is the bitstream's identity.**
//
// Builds 34 and 35 both read as bare heartbeat, and I could not tell "the CPU
// is not fetching" from "the new bitstream is not running" from "everything is
// gated off because the core was never released". Three causes, one dark board,
// three times now.
//
// A lamp that is unconditionally 1 answers the first question forever: if LED 5
// is dark, whatever is running is NOT this build, and nothing else on the board
// means anything. (The flash was also read back with --verify and matches, so
// this is belt and braces -- but the belt costs one LUT.)
//
// The rest is the fetch chain in order, each with exactly one meaning:
//   LED 4  the core was RELEASED (loading went low at least once)
//   LED 3  the CPU fetched ANYTHING from ROM after release
//   LED 2  it presented $001FFE specifically
//   LED 1  rom_rdy went high for $001FFE
//
// Read them left to right and the first dark lamp names the fault.
assign led[1] = ~1'b0;            // his LED 5: OFF -- minimise LED switching noise (Dennis's test)
// **Count VRAM writes, do not just latch one.**
//
// `vram_written` is sticky, so it lights on a SINGLE write -- indistinguishable
// from the game filling video memory. Hardware shows it lit on boots with no
// lines on screen, which is exactly what one stray write looks like.
//
// Lines need a flood: clearing VRAM alone is thousands of writes. So show a
// high bit of a counter instead. It stays dark for a handful of writes and
// only lights once the game is genuinely filling memory.
//
// 2^12 = 4096 writes before it lights. A VRAM clear passes that easily; a few
// scattered writes never will.
reg [12:0] vram_wr_cnt = 0;
always @(posedge clk_sys)
    if (!loading && o_vram0_we && !vram_wr_cnt[12]) vram_wr_cnt <= vram_wr_cnt + 1'b1;
assign led[2] = ~1'b0;            // his LED 4: OFF
// The "can the CPU address above 256 KB?" question is answered in the source,
// not by an LED: pce_top masks it by construction --
//
//     ROM_A <= "0000"&CPU_A(17 downto 0) when rom_sz = X"04"   -- 256K
//
// The top four bits are hardwired zero, so rom_a[21:18] can never be non-zero
// and a check on it would be a constant, not a measurement. Removed rather
// than left dark, because an LED that cannot light looks like a passing test.
// ---------------------------------------------------------------------------
// The vblank-interrupt diagnostic. See huc6270.vhd's port list for the full
// truth table; in short, with led[3] = guard reached and led[4] = VDISP fell:
//
//   led[3] dark              -> TILE_CNT never reaches HDS_END_POS - 2.
//                               Horizontal timing: HSYNC_F resets TILE_CNT
//                               unconditionally, so the compare can miss on
//                               every line of every frame.
//   led[3] lit, led[4] dark  -> guard reachable, vertical timing dead.
//   both lit                 -> timing is fine and CR_IE_VC was never set:
//                               the game never enabled the interrupt, which
//                               points back at the boot-path/VRAM theory.
//
// Both are sticky, so a single occurrence latches -- these answer "did this
// EVER happen", which is the question. They are one flop each inside the VDC
// with fanout one; seventeen wide debug ports once broke timing on this exact
// path, so the budget here is deliberately tiny.
assign led[3] = ~1'b0;            // his LED 3: OFF
assign led[4] = ~1'b0;            // his LED 2: OFF
// Self-check: both bits above are sampled inside `if DCK_CE = '1'`. If the dot
// clock is dead they read dark for a reason that has nothing to do with the
// guard. led[5] MUST be lit for led[3] and led[4] to mean anything.
// **Was `led[5] = loading` -- the ONLY non-inverted assignment in this file, and
// the one that produced a contradictory reading.**
//
// Hardware: LED 4 lit (state 4 = S_RUN) with LED 1 dark. `loading` is cleared on
// the same line of S_VERIFY that moves to S_RUN, so those two cannot both be
// true. One lamp was lying, and this is the one that broke the convention.
//
// `FPGA_WORKFLOW.md` gained a rule TODAY saying always write `~signal` so LIT
// always means TRUE -- and this line, written before that rule, is exactly what
// it was written about. Now inverted like every other lamp: **LIT = still
// loading.**
assign led[5] = ~1'b0;            // his LED 1: OFF. Taps kept by; only the heartbeat switches.
// LOOPED: lit only if the loader ever restarted after the first load.
//
// This was reloads[0], which TOGGLES per reload -- so "loaded once" and
// "looping fast" both look like a lit LED, and telling them apart by eye is
// impossible. That is the same trap as phase 0's anchor bits, which toggled
// at 43 MHz and merely looked dim. A diagnostic that needs the eye to resolve
// a fast toggle is not a diagnostic.
//



// ---------------------------------------------------------------------------
// IS THE CPU ACTUALLY RUNNING?
//
// Every diagnostic so far checks a VALUE -- flash byte, stored byte, init
// done -- and all of them were already correct while the CPU sat deadlocked on
// its first read. A value can be right in a machine that is doing nothing.
// These two measure ACTIVITY instead.
//
// The screen supports this reading: side bars mean hbl/vbl are toggling and
// huc6260 is drawing the border palette, so the video path works. The active
// area is black because the VDC is rendering an empty VRAM. Nothing has been
// written to it.
// DOES THE CPU READ THE RESET VECTOR CORRECTLY?
//
// The CPU now fetches continuously (the cache fixed the starvation) but never
// asserts VRAM0_WE. Fetching without doing anything is what executing GARBAGE
// looks like -- so the question is whether the bytes it receives are right.
//
// The ROM cache is new, untested, and sits directly in the instruction path.
// It returns a byte selected out of a cached 32-bit word, and if that lane
// select is wrong every instruction is wrong while fetches continue happily.
//
// At reset the HuC6280 sets MPR7 = $00, so logical $E000-$FFFF maps to
// physical $000000-$001FFF and the reset vector is read from $001FFE. In
// R-Type II that byte is 0x27 (the vector is 27 e1 -> $E127).
//
// This checks the real ROM through the real cache at a known address, so it
// validates the tag compare, the byte-lane select, and that the CPU is
// actually reading the vector -- all at once.
//
// Lit  -> the cache is correct; the CPU gets right bytes and the fault is
//         elsewhere.
// Dark -> the CPU never read $001FFE correctly, and it has been executing
//         nonsense from its first instruction.
// DOES pce_top EMIT ANY NON-BLACK PIXEL?
//
// Sampled only while the VDC says we are inside the active area, so blanking
// cannot set it. Lit means the core produces colour and the loss is in
// pce_video or HDMI; dark means the VDC/VCE outputs black, which points at the
// palette and the display-enable bits rather than at memory.
reg core_pixel_nonzero = 0;
always @(posedge clk_sys)
    if (!loading && o_video_ce && !o_video_hbl && !o_video_vbl &&
        {o_video_r, o_video_g, o_video_b} != 9'd0)
        core_pixel_nonzero <= 1'b1;

// DOES THE VDC EVER RAISE ITS INTERRUPT?
//
// The cache is proven correct: the CPU read $001FFE and got 0x27, the real
// reset vector. So it executes genuine R-Type II code, continuously, and
// still never writes VRAM. It is stalled somewhere SPECIFIC.
//
// A PC Engine game's boot sequence waits for vertical blank before touching
// video memory -- either polling the VDC status register or waiting on this
// interrupt. If the VDC never signals VBLANK the game spins forever and never
// reaches its VRAM setup, which is precisely the observed state.
//
// Lit  -> the VDC does interrupt; the stall is elsewhere in the boot code.
// Dark -> the VDC never interrupts, and the game is waiting for a vertical
//         blank that never arrives.
// HOW FAR INTO THE BOOT SEQUENCE DOES THE CPU ACTUALLY GET?
//
// The VDC-interrupt check came back dark, but that was a weaker test than I
// claimed: the VDC does not raise IRQ until the game ENABLES it in the control
// register, and a game may poll the status register instead. Dark there does
// not prove the VDC's timing is broken.
//
// These are hard checkpoints from the disassembly instead. R-Type II's boot is:
//
//     SEI / CSH / CLD / LDA #$FF / TAM #$01 / LDA #$F8 / TAM #$02
//     LDA #$05 / STA $0400      <-- VCE control register, instruction 6
//
// So DBG_VCE_WR must fire almost immediately. If it does not, the CPU is
// failing within a handful of instructions while still fetching happily --
// which would mean TAM is mismapping and everything after it runs from the
// wrong bank.
// WHY DOES THE VDC NEVER ASSERT ITS VRAM WRITE STROBE?
//
// The CPU writes VDC registers (proven) and vram_written -- which watches
// o_vram0_we at the top, BEFORE memory_ctrl sees it -- stays dark. pce_top has
//
//     VRAM0_WE <= VRAM0_WRITE and not VRAM0_ADDR(15);
//
// so there are exactly two possibilities, and these separate them.
//
//   raw write lit + A15 lit  -> the mask is discarding every write; the VDC's
//                               address register has a stray high bit
//   raw write dark           -> the VDC never even attempts a write, and the
//                               fault is inside huc6270 or in how the CPU's
//                               data-port writes reach it
// INSIDE THE VDC. RAM_WE never asserts, and it can only do so when
// SLOT = CPU and CPUWR_EXEC = '1'. These follow the chain to that point.
//
//   vbl_seen        a FALLING EDGE of VDISP -- the VDC entering vertical
//                   blank. Deliberately not IRQ_VBL: that is gated on the
//                   game's CR_IE_VC enable bit, so a dark IRQ proves nothing.
//                   VDISP falls every frame regardless, so this answers "is
//                   the VDC's vertical timing running at all".
//   cpuwr_pend_seen the CPU wrote VDC register $02, the VRAM data port. If
//                   this is dark the CPU never asks for a VRAM write at all.
//   slot_cpu_seen   the slot machine reaches a CPU slot. If dark, the VDC
//                   could not service a write even if one were pending.
// HOW FAR DOES THE GAME'S VDC SETUP GET?
//
// Hardware says the VDC is healthy: VDISP falls every frame and the slot
// machine reaches CPU slots. But the CPU never writes register $02, the VRAM
// data port. So the game programs SOME registers and never reaches the code
// that fills video memory.
//
// The CPU selects a register by writing $00, then accesses it via $02/$03.
// These say which it selects and whether it ever drives the data port at all.
//
//   ar2_seen   the VRAM data register was ever selected
//   ar5_seen   the control register was ever selected -- CR holds the vblank
//              interrupt enable, and without it IRQ_VBL can never fire, so a
//              game polling the status bit would spin forever
//   wr_hi_seen a VDC write to $03, the high byte, which is what actually
//              triggers a VRAM write
// IS THE CPU'S WRITE DATA REACHING THE VDC AT ALL?
//
// Hardware says AR is NEVER 2 and NEVER 5, yet VDC writes definitely happen.
// The VDC sets its register pointer with
//
//     when "00" => AR <= DI(4 downto 0);
//
// so if DI arrives as zero, AR can only ever be zero -- and every register
// write stores zero too. The CPU would appear to program the VDC while
// configuring nothing, which matches every symptom exactly.
//
//   ar_nonzero_seen  AR ever held any non-zero value  -- PROVEN LIT
//   ar2_seen         AR ever held exactly 2, the VRAM data register. A VRAM
//                    write needs this specific value when $03 is written;
//                    non-zero alone could be 5, the control register.
//   cpuwr_pend_seen  the VDC accepted a VRAM write request, i.e. the write to
//                    $03 landed WHILE AR was 2. This is the last link before
//                    CPUWR_EXEC and RAM_WE.
//
// Both dark -> the write-data path to the VDC is broken.
// AR non-zero  -> the pointer works and the game genuinely never selects 2 or 5.
// SHOW AR ITSELF, ALL FIVE BITS.
//
// The game never enables the vblank interrupt, so it is not stalling there.
// And AR is non-zero but never 2 and never 5 -- which means I have been
// testing one value per build when I could simply READ THE REGISTER.
//
// A sticky bitwise OR of AR says which bits have ever been set, and so which
// registers the game has ever selected. Five LEDs carry it, with the
// heartbeat keeping the sixth.
//
//     00001  only registers 0 and 1  -- MAWR/MARR, the VRAM address
//     00011  0..3, so VWR (2) was reached after all
//     00101  includes 4 or 5, so CR was selected
//     01011  reaches 8..11, the scroll registers
//
// This is worth more than any further single-bit test: it turns "which of my
// guesses is right" into "what is the machine actually doing".
// DOES WORK RAM ACTUALLY WORK?
//
// It was enabled today and never verified -- the same mistake as this morning,
// when the ROM path was assumed rather than measured. The stack and zero page
// both live here, so if reads do not return what was written the CPU executes
// garbage.
//
// And garbage is what the evidence looks like: AR's sticky OR is all ones,
// which random values produce just as readily as a full register sweep, and
// the pattern CHANGES BETWEEN BOOTS. A deterministic system does not vary
// unless something uninitialised or marginal is feeding it.
//
//   ram_write_seen    the CPU ever wrote work RAM at all
//   ram_read_nonzero  a read ever returned a non-zero byte. Block RAM powers up
//                     zeroed, so this only lights if something written came
//                     back -- which is the property that matters.
// WHERE IS THE ROM CORRUPT -- SCATTERED, OR IN ONE PLACE?
//
// Power is now eliminated too: same inconsistency on a proper adapter. Every
// logic hypothesis is eliminated by measurement, and the ROM in SDRAM still
// returns a wrong byte on some boots and not others.
//
// Two spot checks could only say "sometimes wrong". Four addresses spread
// across the 256 KB image, each on its own LED, say WHERE -- and that
// distinguishes the two remaining explanations:
//
//   scattered across all four -> the SDRAM path or timing. Corruption would
//                                not respect address ranges.
//   clustered on one or two   -> the ROM cache's tag logic. A tag compare
//                                that aliases would corrupt specific lines
//                                while leaving others perfect.
//
// Reference bytes read from the actual image:
//     $000000 -> 0x62      $010000 -> 0xCE
//     $001FFE -> 0x27      $020000 -> 0xE0
//
// **Every one of these is LIT-MEANS-BAD**, like rom_mismatch before it.
// WHO IS WRITING OVER THE FIRST 8 KB?
//
// Six boots identical: $000000 and $001FFE wrong, $010000 and $020000 correct.
// Clustered, not scattered -- so something WRITES over the low 8 KB rather
// than the memory failing to hold it.
//
// rom_loader ties ram_write low in S_RUN, so after loading completes the CPU
// port of memory_ctrl should see ZERO writes. Any write at all is the culprit,
// and its address names the source.
//
//   late_write   a write arrived on the CPU port after loading finished
//   late_lo      ...and it was below 8 KB, i.e. on top of the ROM
//
// Both lit-means-bad. If late_write is dark the writes are not coming through
// this port at all, and the corruption arrives some other way -- which would
// point at the VDP port's address mapping instead.
reg late_write = 0;
reg late_lo    = 0;
always @(posedge clk_sys) begin
    if (!loading && ram_write && ram_req) begin
        late_write <= 1'b1;
        if (ram_addr < 23'h002000) late_lo <= 1'b1;
    end
end

// HOW MUCH OF THE ROM HAS THE CPU ACTUALLY EXECUTED?
//
// With the detector gated properly the ROM reads clean on four boots in five,
// so it is not systematically corrupt -- the earlier readings were my own
// instrument. Nothing overwrites it either. The machine underneath is sound.
//
// So the open question is the original one: the CPU runs and configures the
// VDC but never loads graphics. What is not known is whether it is MAKING
// PROGRESS through the game's code or SPINNING in one place.
//
// A sticky OR of rom_a[17:13] answers it: which 8 KB banks of the 256 KB image
// has the CPU ever fetched from. Five bits, five LEDs.
//
//     00001   only the first 8 KB -- stuck in the reset bank, barely running
//     00011   two banks -- got out of the boot code and no further
//     11111   ranged across the whole image -- genuinely executing, and the
//             fault is something it is waiting on rather than where it is
//
// Same lesson as reading AR directly: display the value, do not test one guess
// about it per build.
// WHERE IS THE CPU RIGHT NOW?
//
// The sticky OR proved it ranges over the whole ROM, so it executes properly
// and is WAITING on something. A sticky bit cannot show where it waits --
// it accumulates everything the CPU ever touched.
//
// This samples the CURRENT fetch bank about twice a second instead. A CPU
// spinning in a poll loop sits in one bank, so the display holds steady on a
// single value; a CPU making progress keeps changing it.
//
// Read it as a number, 5th LED = bit 0 through 1st LED = bit 4, and tell me
// whether it is STEADY or CHANGING. Steady is the useful answer: it names the
// 8 KB bank the wait loop lives in, and the game's code there says what it is
// polling.
// WHICH INTERRUPT IS THE GAME WAITING FOR?
//
// The boot code spins on LDA $40 / CMP $40 / BEQ with the timer off, so it
// waits on IRQ1 -- the VDC. IRQ_N is the NOR of six sources and only IRQ_VBL
// was ever measured, during the period when the CPU ran garbage, so that
// reading is void.
//
//   ie_vc / ie_rc   which enable bit the game actually sets
//   irq_vbl/irq_rcr which source actually fires
//   irq_any         ANY VDC source asserted
//
// All lit-is-good here. If the game enables one and it never fires, that names
// the bug precisely.
// Both halves, because an interrupt working needs both. The VDC must ASSERT,
// and the CPU must TAKE it -- clear its I flag and vector through $FFF8. The
// manual (H8-13) puts the IRQ1 vector at physical $001FF8/$001FF9, so a fetch
// from there is proof the interrupt was actually serviced.
//
// Measuring only the VDC side would have meant discovering the other half in a
// second build.
// FIRE THE INTERRUPT OURSELVES.
//
// The VDC never raises one and the game waits at $0235 forever. VIDEO_VBL
// from the VCE does work -- it is what draws the border -- so use its rising
// edge to give the CPU the tap the VDC is withholding.
//
// A short pulse, not a level: the CPU takes the interrupt once, runs its
// service routine, and returns. A held level would re-trigger on return and
// trap it in the handler.
//
// Forced INSIDE the VDC, not on the CPU's IRQ line. Pulling IRQ1_N directly
// would vector the CPU into its handler, which then reads the VDC status
// register to learn which interrupt fired, finds no flag set, and returns
// having done nothing -- the game would keep hanging while the test appeared
// to work. Setting the flag itself means the status register reports it and a
// read clears it, exactly as real hardware behaves.
//
// It is also gated on CR_IE_VC inside the VDC, so it can only fire an
// interrupt the game has actually asked for.
//
// **This is a test, not a fix.** If the game draws, it confirms the diagnosis
// and proves everything downstream at the same time.
// **Held off for ~0.8 s after loading**, so the boot code has time to run
// before anything is fired at it. The game does SEI as its first instruction
// so interrupts are masked until it chooses CLI, which should make an early
// pulse harmless -- but "should" has been carrying too much weight today, and
// an interrupt landing mid-setup would have us chasing a fault we created.
//
// ~0.8 s is generous: the whole boot sequence to the wait loop is
// milliseconds.
reg [25:0] boot_dly = 0;
always @(posedge clk_sys)
    if (!loading && !boot_dly[25]) boot_dly <= boot_dly + 1'b1;

reg        vbl_d = 0;
reg [7:0]  irq_hold = 0;
wire       force_irq = |irq_hold;
always @(posedge clk_sys) begin
    vbl_d <= o_video_vbl;
    if (boot_dly[25] && o_video_vbl && !vbl_d) irq_hold <= 8'd64;
    else if (|irq_hold)                        irq_hold <= irq_hold - 1'b1;
end

// Did the CPU take it? The IRQ1 vector is at physical $001FF8/$001FF9.
// **Verify the instrument before trusting it.** The force is unconditional
// and fires on every vertical blank, so IRQ_VBL should be seen on 100% of
// boots. Hardware shows ~50%. Either the force is not firing, or something
// clears IRQ_VBL before the sticky bit catches it -- and the CPU reading the
// VDC status register does exactly that.
//
// So latch the force itself, and the CPU's IRQ1 input, rather than inferring
// both from a downstream flag.
reg force_fired = 0;
reg irq1_low_seen = 0;
always @(posedge clk_sys) begin
    if (force_irq)    force_fired   <= 1'b1;
    if (!o_vdc_irq_n) irq1_low_seen <= 1'b1;
end

reg forced_taken = 0;
always @(posedge clk_sys)
    if (!loading && o_rom_rd && (o_rom_a == 22'h001FF8 || o_rom_a == 22'h001FF9))
        forced_taken <= 1'b1;

// **THE INSTRUMENT TAP, PIPELINED. Read this before adding another sticky bit.**
//
// Build 30 was described in its own commit as "no new logic, existing sticky
// bits re-routed to LEDs". It came back at 42.380 MHz against a 43.2 floor with
// real Setup TNS -- WORSE than build 28.
//
// The description was wrong. Those bits were unused, so synthesis had deleted
// them AND everything feeding them. Routing them to LEDs resurrected a 22-bit
// address comparator and a byte comparator hanging directly off o_rom_a/rom_do
// -- the CPU's instruction fetch path, which is the critical path in this
// design. Not new logic; NEWLY RETAINED logic, which costs exactly the same.
//
// A sticky bit does not need its answer in the same cycle. Register the taps
// once, then compare from the registered copies: the wide comparators move off
// the fetch path and into a slack-rich corner, at the price of one cycle of
// latency that nothing here can observe.
reg [21:0] dbg_rom_a  = 0;
reg [7:0]  dbg_rom_do = 0;
reg        dbg_rom_rd = 0, dbg_rom_rdy = 0, dbg_loading = 1;
always @(posedge clk_sys) begin
    dbg_rom_a   <= o_rom_a;
    dbg_rom_do  <= rom_do;
    dbg_rom_rd  <= o_rom_rd;
    dbg_rom_rdy <= rom_rdy;
    dbg_loading <= loading;
end

reg ie_any_s = 0, irq_vbl_s = 0, irq_rcr_s = 0, irq_any_s = 0, vec_taken_s = 0;
always @(posedge clk_sys) if (!loading) begin
    if (o_cr_ie_vc | o_cr_ie_rc) ie_any_s <= 1'b1;
    if (o_irq_vbl)  irq_vbl_s <= 1'b1;
    if (o_irq_rcr)  irq_rcr_s <= 1'b1;
    if (o_irq_any)  irq_any_s <= 1'b1;
    if (dbg_rom_rd && (dbg_rom_a == 22'h001FF8 || dbg_rom_a == 22'h001FF9))
        vec_taken_s <= 1'b1;
end

reg [24:0] slow = 0;
reg [4:0]  bank_now = 0;
always @(posedge clk_sys) begin
    slow <= slow + 1'b1;
    if (slow == 0 && !loading && o_rom_rd) bank_now <= o_rom_a[17:13];
end

reg [4:0] bank_or = 0;
always @(posedge clk_sys)
    if (!loading && o_rom_rd) bank_or <= bank_or | o_rom_a[17:13];

reg mism_00 = 0, mism_1F = 0, mism_10 = 0, mism_20 = 0;
always @(posedge clk_sys) begin
    if (!loading && rom_rdy && rom_hit) begin
        if (o_rom_a == 22'h000000 && rom_do != 8'h62) mism_00 <= 1'b1;
        if (o_rom_a == 22'h001FFE && rom_do != 8'h27) mism_1F <= 1'b1;
        if (o_rom_a == 22'h010000 && rom_do != 8'hCE) mism_10 <= 1'b1;
        if (o_rom_a == 22'h020000 && rom_do != 8'hE0) mism_20 <= 1'b1;
    end
end

reg ram_write_seen = 0;
reg ram_read_nonzero = 0;
// Does the CPU ever ADDRESS the work RAM page? Needs MPR1 = $F8 from TAM #$02.
reg ram_sel_seen = 0;
// Sanity: does the CPU write ANYWHERE? If this is dark, nothing else matters.
// STILL reads the dead o_any_wr (see the correction above w_dbg_cpu_wr's own
// declaration) -- kept as-is so this specific latch's history is legible;
// any_wr_real_seen right below is the trustworthy replacement.
reg any_wr_seen = 0;
always @(posedge clk_sys) begin
    if (!loading && o_ram_we)          ram_write_seen   <= 1'b1;
    if (!loading && o_ram_sel)         ram_sel_seen     <= 1'b1;
    if (!loading && o_any_wr)          any_wr_seen      <= 1'b1;
    if (!loading && o_ram_do != 8'd0)  ram_read_nonzero <= 1'b1;
end

// #31 round 6: the real replacement, driven by w_dbg_cpu_wr (genuinely wired
// to pce_top_extram.vhd's new DBG_CPU_WR port -- CPU_CE and not CPU_WR_N,
// any address, any write cycle). Not gated on !loading: the whole point this
// round is to also catch a write during a repeated/held reset, if that is
// what is actually happening -- loading only ever gates the flash-copy
// phase, unrelated to reset_n.
reg any_wr_real_seen = 0;
always @(posedge clk_sys) if (w_dbg_cpu_wr) any_wr_real_seen <= 1'b1;

// AR held exactly 2 -- re-checked, since the sticky OR cannot distinguish
// "selected register 2" from "held a value with bit 1 set".
reg ar2_exact = 0;
always @(posedge clk_sys)
    if (!loading && o_ar == 5'd2) ar2_exact <= 1'b1;

reg [4:0] ar_or = 0;
always @(posedge clk_sys)
    if (!loading) ar_or <= ar_or | o_ar;

reg ar_nonzero_seen = 0;
reg ar2_seen = 0;
reg cpuwr_pend_seen = 0;
always @(posedge clk_sys) begin
    if (!loading && o_ar != 5'd0)  ar_nonzero_seen <= 1'b1;
    if (!loading && o_ar == 5'd2)  ar2_seen        <= 1'b1;
    if (!loading && o_cpuwr_pend)  cpuwr_pend_seen <= 1'b1;
end

reg vbl_seen = 0;
reg vdisp_d = 0;
reg slot_cpu_seen = 0;
always @(posedge clk_sys) begin
    vdisp_d <= o_vdisp;
    if (!loading && vdisp_d && !o_vdisp) vbl_seen <= 1'b1;   // falling edge
    if (!loading && o_slot_cpu)    slot_cpu_seen   <= 1'b1;
end

reg vram_write_raw_seen = 0;
reg vram_a15_seen = 0;
always @(posedge clk_sys) begin
    if (!loading && o_vram_write_raw) vram_write_raw_seen <= 1'b1;
    if (!loading && o_vram_a15)       vram_a15_seen       <= 1'b1;
end

reg vce_written = 0;
reg vdc_written = 0;
always @(posedge clk_sys) begin
    if (!loading && o_vce_wr) vce_written <= 1'b1;
    if (!loading && o_vdc_wr) vdc_written <= 1'b1;
end

// Did the CPU ever address anything outside the reset bank? The HuC62 Tech
// Notes' boot shape is: init, then sit in a loop waiting for VSYNC. Everything
// real happens after that, and all of it lives in other banks.
reg above8k_seen = 0;
always @(posedge clk_sys)
    if (!dbg_loading && dbg_rom_rd && dbg_rom_a[21:13] != 9'd0) above8k_seen <= 1'b1;

reg vdc_irq_seen = 0;
always @(posedge clk_sys)
    if (!loading && !o_vdc_irq_n) vdc_irq_seen <= 1'b1;

reg reset_vec_ok = 0;
always @(posedge clk_sys)
    if (!dbg_loading && dbg_rom_rdy && dbg_rom_a == 22'h001FFE && dbg_rom_do == 8'h27)
        reset_vec_ok <= 1'b1;

// **Build 34: the byte the CPU actually fetches at the reset vector.**
//
// Build 33 measured address 0 with the loader's S_VERIFY read and got $0x. That
// reading is real but ambiguous, and the ambiguity is documented in this repo:
// S_VERIFY runs immediately after the 256 KB write burst, and "the first read
// after a long write burst is unreliable -- measured on hardware, deterministic,
// exactly one read". I measured with the one read known to lie.
//
// A CPU fetch of $001FFE happens long after the burst, so it carries no
// turnaround artefact. Capture the byte AND a bit saying the fetch was seen, so
// "wrong byte" and "never fetched" stay different readings -- which is also the
// thing reset_vec_ok could never tell us, having never read true in any build.
// **Build 35 splits build 34's single dark lamp into its three causes.**
//
// vec_seen required address AND rom_rdy in the same cycle and never fired. But
// rom_rdy means "the byte on rom_do belongs to the address you are asking for",
// which on a cache MISS is low for several cycles while the line is fetched --
// so one bit could not tell "never addressed" from "addressed, never ready".
// Earlier builds did see fetches in page 31; that is why max_page had to
// exclude it. So the address is being presented and the strict pairing is the
// suspect, not the CPU.
// Any ROM fetch at all, once the core is released. If this is dark the CPU is
// not fetching ANYTHING, which is a completely different fault from "it does not
// fetch $001FFE".
reg any_fetch_seen = 0;
always @(posedge clk_sys)
    if (!dbg_loading && dbg_rom_rd) any_fetch_seen <= 1'b1;

reg       vec_addr_seen = 0;   // $001FFE was PRESENTED at all
reg       vec_rdy_seen  = 0;   // ...and rom_rdy was high for it
reg [7:0] vec_byte      = 0;   // the byte at that moment
always @(posedge clk_sys) if (!dbg_loading) begin
    if (dbg_rom_rd && dbg_rom_a == 22'h001FFE)
        vec_addr_seen <= 1'b1;
    // -- INSTRUMENT A capture is in its own block below --
    if (dbg_rom_rdy && dbg_rom_a == 22'h001FFE && !vec_rdy_seen) begin
        vec_byte     <= dbg_rom_do;
        vec_rdy_seen <= 1'b1;
    end
end

// (Instrument A2-min removed 2026-09-02 -- the C_RD1 livelock it found is
//  fixed by the CHIP48_BURST single wide read in pce_sdram_ctrl.v. LEDs back
//  to the vec_* map to test whether vec_rdy_seen now lights.)

reg [21:0] fetches = 0;
reg        vram_written = 0;
reg [21:0] rom_a_d = 0;

always @(posedge clk_sys) begin
    rom_a_d <= o_rom_a;
    // Count address CHANGES, not the level: rom_rd is held across many cycles.
    if (!loading && o_rom_rd && (o_rom_a != rom_a_d))
        fetches <= fetches + 1'b1;
    // The CPU programming video memory is the real proof of life. Anything on
    // screen has to pass through here first.
    if (!loading && o_vram0_we)
        vram_written <= 1'b1;
end





// ---------------------------------------------------------------------------
// GAO TAPS round 3 -- the loader cache-hit + the data.
// Round 2: SDRAM read COMPLETES (p2_ack toggles, sdst runs full cycles), but
// rom_do = $0a constant (should be $62) and rom_hit/rom_rdy dead forever ->
// loader re-fetches endlessly. Is it wrong DATA, or the hit logic?
// syn_keep COMMENT form (nand2mario) -- gowinsynthesis honours it; no XOR-LED
// hack, so nothing but the heartbeat switches.
reg [7:0]  g_ram_dw  ;   // pce_sdram_ctrl ram_dout_w[7:0]
reg [7:0]  g_linedat ;   // loader.line_data[7:0]
reg [7:0]  g_linetag ;   // loader.line_tag[7:0]
reg [3:0]  g_roma    ;   // o_rom_a[5:2] (the tag bits)
reg        g_lvalid  ;   // loader.line_valid
reg        g_fetching;   // loader.fetching
reg        g_lhit    ;   // loader.line_hit
reg [2:0]  g_cstate  ;
reg [3:0]  g_sdst    ;
reg [2:0]  g_ldst    ;
reg        g_p2ack   ;
reg        g_rom_rdy ;
reg        g_ram_req ;
reg        g_ram_busy;
always @(posedge clk_sys) begin
    g_ram_dw   <= ram_dout_w[7:0];
    g_linedat  <= loader.line_data[7:0];
    g_linetag  <= loader.line_tag[7:0];
    g_roma     <= o_rom_a[5:2];
    g_lvalid   <= loader.line_valid;
    g_fetching <= loader.fetching;
    g_lhit     <= loader.line_hit;
    g_cstate   <= mem_cstate;
    g_sdst     <= mem_sdst;
    g_ldst     <= loader.state;
    g_p2ack    <= mem_p2ack;
    g_rom_rdy  <= rom_rdy;
    g_ram_req  <= ram_req;
    g_ram_busy <= ram_busy;
end

// ---------------------------------------------------------------------------
// GAO TAPS round 4 -- re-prove the boot path on the clean instrument.
// Round 3 (clean: LEDs off, keep-sink in the heartbeat, no fast pin) showed the
// CPU fetching and executing, but only had o_rom_a[5:2] -- no high address
// bits, no data-vs-ROM check, no VDC taps. Round 4 carries the clean re-proof
// forward, in bisect order, with two .gao capture configs on ONE bitstream:
//
//   4a  trigger = first o_rom_rd rising after reset_n. Re-proves the reset-
//       vector fetch ($001FFE -> $27,$E1) and the reset routine at $E127.
//       Read: {g_romahi,g_roma,g_romalo}, g_romdo, g_rom_rdy, g_lhit, g_ldst,
//       g_cstate.
//   4b  trigger = reset_n high + long delay, OR a toggle of g_vblcnt[0].
//       Says whether the tail loop is the documented vsync_wait or a hang, and
//       whether the CPU ever writes VRAM.
//       Read: {g_romahi,g_roma,g_romalo}, g_vblcnt, g_vs, g_ivec, g_vramwecnt,
//       g_forceirq, g_romdo.
//
// TWO PA2091s FROM THE FIRST TWO ROUND-4 BUILDS (build instance):
//
// (a) o_vdc_irq_n, o_irq_vbl, o_vdc_wr, o_vdc_wr_a have ZERO drivers in this
//     tree -- declared wires (line ~293) left behind when the huc6270 /
//     pce_top_extram diagnostic ports were removed 2026-09-01. The sticky
//     instruments reading them (vdc_written, irq1_low_seen, vdc_irq_seen,
//     irq_vbl_s, vce_written) have been latching constant 0 since. So every
//     LED-era "VDC never wrote / IRQ never seen" reading is void for a SECOND
//     reason, independent of the LED trap: it measured a dead wire.
//
// (b) A NEW reg that does `X <= <expr>` on clk_sys deduplicates against ANY
//     existing same-clock reg with the identical expression -- g_vbl vs
//     svbl_d, g_vramwe vs vram_we_r -- and GAO then cannot find the merged
//     name. Happens even when the other reg is dead code.
//
// So round 4 taps only signals wired at the pce_top boundary (no re-adding
// ports inside the borrowed VDC -- Workshop REALIGN "instrument at the
// boundary"), and does not copy any raw signal another reg copies -- it
// COUNTS (Workshop rule 1: measure activity, not values):
//   g_vblcnt    = += o_video_vbl each cycle. Advances in bursts if the VDC's
//                 vblank is toggling; flat if it is dead.
//   g_vramwecnt = += o_vram0_we. Climbing == the CPU is drawing.
//   g_vs        = o_video_vs (vsync -- no other same-clock copy of it).
//   g_forceirq  = force_irq (line ~1842). Splits "CPU left the loop on its
//                 own" from "left it only because we forced IRQ1".
//   g_ivec      = the $001FF8/9 IRQ1-vector fetch (survived round 4a synth).
// Gap, acknowledged: no clean boundary signal for a VDC *register* write. If
// 4b shows the CPU escaping and g_vramwecnt climbing, register writes happened
// by construction (no MAWR, no VRAM upload).
//
// g_roma is NOT duplicated here either: round 3's g_roma already captures
// o_rom_a[5:2] from this clock. Round 4 adds only the missing bits --
// g_romahi = [15:6], g_romalo = [1:0]. Full address = {g_romahi,g_roma,g_romalo}.
// SECOND round-4 build (PA2091 on g_vbl, g_vramwe): a NEW reg that captures
// `X <= <expr>` on clk_sys deduplicates against ANY existing same-clock reg
// with the identical expression -- svbl_d <= o_video_vbl (line ~889),
// vram_we_r <= o_vram0_we (line ~532) -- even when that existing reg is itself
// dead (all LEDs are ~1'b0), because the merge happens at netlist level. So
// round 4 does not copy a raw signal that anything else copies: it counts.
// A counter's value is not bit-identical to a level, and a count is the better
// instrument anyway (Workshop rule 1: measure activity, not values):
//   g_vblcnt    -- clk_sys cycles o_video_vbl has been high. Advances in
//                  bursts if the VDC's vblank is toggling; flat if it is dead.
//   g_vramwecnt -- VRAM write strobes seen. Climbing == the CPU is drawing.
reg [9:0]  g_romahi   ;  // o_rom_a[15:6]
reg [1:0]  g_romalo   ;  // o_rom_a[1:0]
reg [7:0]  g_romdo    ;  // rom_do -- the byte delivered to the CPU
reg [3:0]  g_vblcnt   ;  // += o_video_vbl each cycle -- VDC vblank activity
reg        g_vs       ;  // o_video_vs  -- VDC vsync pulse (no other copy)
reg [7:0]  g_vramwecnt;  // += o_vram0_we -- VRAM writes = the CPU drawing
reg        g_forceirq  ;  // force_irq   -- boot-time forced-IRQ1 window
reg        g_ivec     ;  // CPU fetched the IRQ1 vector ($001FF8/9) -- IRQ taken
reg        g_resetn   ;
reg        g_loading  ;
always @(posedge clk_sys) begin
    g_romahi    <= o_rom_a[15:6];
    g_romalo    <= o_rom_a[1:0];
    g_romdo     <= rom_do;
    g_vblcnt    <= g_vblcnt    + {3'd0, o_video_vbl};
    g_vs        <= o_video_vs;
    g_vramwecnt <= g_vramwecnt + {7'd0, o_vram0_we};
    g_forceirq  <= force_irq;
    g_ivec      <= o_rom_rd && (o_rom_a == 22'h001FF8 || o_rom_a == 22'h001FF9);
    g_resetn    <= reset_n;
    g_loading   <= loading;
end

// ---------------------------------------------------------------------------
// #129/#130: jcapture2 (github.com/robinsonb5/jcapture2, commit 875305d,
// GPLv3) -- JTAG logic-capture probe, an openocd+Tcl-scripted GAO
// alternative (#122: GAO itself needs ~10 free BSRAM blocks,
// docs/captures/bsram_116.md; this build has far more now WRAM_BRAM is back
// to 0, PARTS_CATALOGUE.md's jcapture2 entry). rtl/jcapture.v +
// rtl/vjtag_gw2a.v + rtl/vjtag_sync_fifo.v (jcapture.v's own FIFO dependency,
// not named in #129's shorthand plan but required to elaborate) vendored
// unmodified.
//
// RETARGETED 2026-09-21 for #130, not just rewired: #129 closed (wram_bram
// ruled out; the CPU never even reaches EXT_RAM_CE in 30 real seconds) and
// its own follow-on names the standing suspect that predates it, #121's
// IO_sdram_dq Setup violation (-6.991 ns slack). Testing that for real means
// watching sd_data_q -- rtl/pce_sdram_bank2.v:385-386, "register the
// physical bus one clk_ram behind the pins", exactly what #121's own SDC
// comment is worried about -- which lives in the clk_ram domain, not
// clk_sys. rtl/vjtag_gw2a.v's `vjtag` module instantiates exactly ONE
// `gwjtag_wrapper`/`GW_JTAG`, this chip's single hard USER-JTAG primitive
// (confirmed by reading that file directly, rung 1/2: the working original,
// not guessed) -- so a SECOND jcapture instance alongside this one is not an
// option, only retargeting the one that exists. #129's own ROM-fetch bus
// (o_rom_a/wram_cpu_ce/rom_rdy/o_rom_rd, all clk_sys) is gone from this
// build as a result; it did its job and the ticket it served is closed.
//
// Bus (all clk_ram-domain, aligned to the SAME cycle a read lands in
// rom_dout/wram_dout -- see pce_sdram_bank2.v's #130 debug-tap comments):
//   [53:22] dbg_sd_data_q[31:0]   -- the actual registered readback value
//   [21:20] dbg_latch2_port[1:0]  -- PORT_ROM(1)/PORT_WRAM(2)/PORT_REFRESH(3)
//                                     /PORT_NONE(0) -- which client this
//                                     sample belongs to (filter for ROM to
//                                     compare against roms/game.pce's own
//                                     known bytes offline; WRAM has no
//                                     independently-known expected value in
//                                     this build)
//   [19:1]  dbg_latch2_addr       -- {row[10:0],col[7:0]}, that client's own
//                                     19-bit sub-address for this exact
//                                     sample -- same shape as rom_addr/
//                                     wram_addr's own port width
//   [0]     sys_rst_n             -- the SAME net #129's g_resetn bus used
//                                     (that one a clk_sys-registered mirror
//                                     of it; this one the real net directly,
//                                     since it's already this file's proven
//                                     reset source for other clk_ram-domain
//                                     logic, e.g. the g6 taps ~line 3040).
//                                     Kept for the ONE trigger condition
//                                     #129 round 1 actually proved reliable
//                                     (posedge, armed clean, real coherent
//                                     waveform) -- everything else jcapture
//                                     trigger-related on this board is still
//                                     untrusted (#129's own unresolved
//                                     contradiction), so this bus doesn't
//                                     invent a new one. Arm on this bit's
//                                     rising edge and read back the next
//                                     1024 real clk_ram cycles unconditionally
//                                     (not gated on latch2_port) -- boot ROM
//                                     reads start within tens of cycles of
//                                     release and continue steadily, per
//                                     #129's own disassembly finding, so this
//                                     window should contain many real
//                                     PORT_ROM samples to filter offline.
//
// Untriggered jcapture_cmd_sample polling (tools/jcapture/
// round2_freerun.tcl's approach) does NOT work for this bus the way it did
// for #129's -- that method takes one snapshot per command, and a real ROM
// read here occupies a single clk_ram cycle out of ~129.6M/s: a 500ms-spaced
// poll would land on latch2_port==PORT_ROM by pure chance almost never.
// This bus needs the streaming per-cycle capture mode instead (round1_reset
// .tcl's own proven approach, not round2_freerun.tcl's).
//
// Sized against WRAM_BRAM=0's freed budget (46/46 -> 40/46 before this
// probe even exists, docs/captures/bsram_116.md): capturewidth=54,
// capturedepth=10 (1024 samples) -- wider than #129's 25-bit bus since the
// data value itself (32 bits) is the whole point this time, not a proxy for
// it. CONFIRM against this build's own synthesis report before trusting the
// budget/margins; back capturedepth off to 9/8 first if it doesn't fit --
// depth costs BSRAM roughly linearly here, width doesn't have slack to give.
//
// Gated at instantiation, not just output -- JCAPTURE=0 must elaborate with
// no extra block RAM, same guarantee WRAM_BRAM's own probe gives above.
//
// Off for #130's WRAM_BRAM=1 trial (2026-09-22): this build tests whether
// wram_bram.vhd boots at all now clk_ram is back to the proven-safe 86.4 MHz
// (rtl/clocks_slow.v) -- a plain hardware boot count, same shape as #128's
// own trial, not a diagnostic capture. WRAM_BRAM=1 needs the BSRAM budget
// this probe was borrowing (docs/PLAN.md #130's own BSRAM-budget note).
//
// TEMPORARY 2026-09-23, #32, RESOLVED same day: flipped to 1 to watch the
// raw companion SPI/m0s pins directly after HID and OSD both showed zero
// response on real hardware despite confirmed-correct Pico firmware.
// Real finding via jcapture2 (tools/jcapture/round1_companion.tcl): before
// a full power-cycle of the board+shield, m0s[3:0] (the real SPI clock/data
// once the external dock is detected) had NEVER shown a single high pulse
// since the last reset, even though shield-DETECTION itself (m0s[2]) was
// working -- the Pico's own SPI master was simply never actually running.
// After a genuine power-cycle (not just an FPGA reflash), the SAME capture
// showed real activity on all four lines -- the link came up.
//
// TEMPORARY AGAIN, same day, RESOLVED: real bus activity confirmed alive
// but the OSD channel specifically never received a single command even
// with real F12 presses during the capture window (round2_osdenable.tcl).
// A follow-on capture (round3_spitarget.tcl) watched mcu_spi_new.v's own
// target-selection register directly and found the real cause: the Pico
// polls sysctrl (target 0) and the SD card (target 3) repeatedly but never
// once touches HID (1) or OSD (2) -- consistent with its own
// sys_wait4fpga()/osd_init() sequence stalling on the menu-XML response
// sysctrl CMD 8 serves. That response was silently uninitialised garbage:
// source/fpga_companion/sys_ctrl.v's own $readmemh referenced a path
// ("src/usb/msxnano_xml.hex") that only exists in MSXnano-MiSTle's own repo
// layout, not here -- Gowin warns (EX3988) but does not fail the build, so
// every build since that file was vendored served garbage on CMD 8 without
// an obvious error. Fixed there: a real, minimal, PCEHeroTN-specific menu
// (source/fpga_companion/pcehero_menu.xml) now exists and is what's
// actually streamed. Reverted back to 0, the normal shipping value.
//
// TEMPORARY AGAIN, 2026-09-23, #31 round 2: flipped to 1 for
// tools/jcapture/round2_bootcheck.tcl -- forgot this the first time through
// (flashed with JCAPTURE still 0, openocd correctly reported "Capture
// width: 0" instead of the expected 58, since the probe was never
// instantiated at all). Revert to 0 once this round's real question is
// answered, same discipline as every round before it.
//
// 0 again, 2026-09-30 (#133): the #31 round was long answered and this was
// never reverted. It frees jcapture's 3 BSRAM blocks (docs/BSRAM_BUDGET.md,
// #170) -- #133's line buffer needs one of them -- and its logic, on a build
// at CLS 85% / clk_sys +1.138 (#185). Instrument builds set it back to 1.
localparam JCAPTURE = 0;

// None of jcapture's outputs drive anything else in this design -- the host
// reads captured samples over JTAG directly (the vdr shift register), which
// Gowin's synthesizer does not treat as a use on its own: with every output
// left as a bare dangling wire, "jcapture"/"vjtag"/"gwjtag_wrapper" and both
// vjtag_register instances all reported NL0002 "swept in optimizing" and the
// whole probe vanished, GW_JTAG included (a syn_black_box attribute alone
// does not exempt an instance from dead-code removal here, syn_keep on the
// dangling wires didn't stop it either, and neither did adding a plain unread
// counter register to consume them -- all three tried and confirmed swept
// before this). This project already hit and solved exactly this problem for
// its own GAO taps (~line 3328, "GAO KEEP without a fast LED"): the only
// thing gowinsynthesis honours here is real fanout, so every jcapture output
// joins that same `gao_keep` XOR reduction below instead of getting its own
// sink -- one proven mechanism, not a second one invented for this ticket.
//
// NOT an LED tap: this build's LEDs are deliberately all constant-off except
// the heartbeat (~line 2122 on, "minimise LED switching noise", Dennis's test
// after the LED-froze-the-CPU finding, RESUME_HERE.md item 2) -- `gao_keep`
// folds into that same heartbeat counter, not a new lamp. NOT wired into
// reset_n/cold_reset either -- #75 removed S1's own reset tap from that exact
// path after a physical pin's noise latched a false reset and broke real
// boots; routing a new, less-trusted signal (an FPGA-internal JTAG debug
// core) into the same tree mid-diagnosis would risk repeating it for no
// benefit #129 asked for.
// #129 hardware finding, 2026-09-21: jcapture.v's own jtag_drsize formula
// (`userwidth < capturewidth ? capturewidth+1 : userwidth`) picks the WRONG
// branch when userwidth==capturewidth (both left at 32 here originally) --
// it needs capturewidth+1 (33: 32 real bits + jcapture's own RLE flag) but
// instead evaluates to userwidth (32), making the actual JTAG DR shift
// register (and `drtojtag`) 1 bit too narrow to carry the RLE flag at all.
// Confirmed on real hardware: the trigger itself fired correctly (that logic
// never touches the DR register), but every dumped sample was garbage --
// the RLE flag silently truncates to always-0, so the host misreads genuine
// run-length "repeat count" entries as if they were literal signal data.
// Fix: userwidth(1) below (the user_d/user_q channel isn't used for
// anything here, so any value < capturewidth clears the ternary correctly).
wire        jcap_trigger_match;
wire [3:0]  jcap_user_ir;
wire        jcap_user_q;
wire        jcap_user_ir_update, jcap_user_update;

// #130 round 2 (2026-09-22): tried adding g10_dq_l (~line 3160) as an
// independent cross-check of round 1's own finding (bits 0/1/3/5/7/13 of
// sd_data_q stuck at 1, 100% of the time -- docs/SDRAM_PORT.md's #130
// round-1 entry). RESULT: g10_dq_l read a constant 0xFFFF on every single
// one of ~30000 real samples -- not the 6-bit-specific pattern expected.
// Root cause, found reading the RTL (not guessed): g10_dq_l only updates
// inside `if ((loader.state == 3'd2) && (ram_addr == 23'h000138))` -- a
// narrow #75-era condition tied to the INACTIVE `memory` engine's OWN
// loader state machine, which never reaches that state at SDRAM_BANK2=1
// (ram_req forced 0). g10_dq_l is not a free-running pad monitor; round 2's
// result is uninformative, not a contradiction of round 1.
//
// #130 round 3 (2026-09-22): replaces g10_dq_l with dbg_write_recent (see
// rtl/pce_sdram_bank2.v's own #130 round-3 comment) -- a 4-cycle history of
// whether a WRITE was issued at the CAS stage, testing the read-after-write
// bus-turnaround hypothesis directly instead of trying to reconfirm round 1
// with a tap that turned out to be dead.
// #32, 2026-09-23: this bus was temporarily repurposed three times this
// session for real-hardware diagnosis of "F12 shows nothing" -- the
// companion SPI/m0s electrical layer (tools/jcapture/round1_companion.tcl),
// whether the OSD-enable command reaches osd_u8g2.v at all
// (round2_osdenable.tcl), and which SPI target the Pico actually selects
// (round3_spitarget.tcl, the one that found the real cause -- see the
// JCAPTURE localparam's own comment above). All three scripts stay in
// tools/jcapture/ if any of those questions need re-asking.
//
// #31, 2026-09-23, RESOLVED same day: this bus was temporarily repurposed
// again (tools/jcapture/round1_sdcbrowse.tcl) after the MCU-read fix
// (source/fpga_companion/sdc_mcu_read.v) still showed "no disk" on real
// hardware despite passing sim. Real finding: STATUS was being sent
// repeatedly (a saturating counter confirmed 15+ times within the first
// 500ms) but the companion never progressed to MCU_READ, even though a
// live capture of this module's own data_out confirmed it really was
// returning the bare 0x00 intended. Root cause, found by reading FPGA-
// Companion's own src/sdc.c directly (not guessed): sdc_init()'s own
// "wait for SD card to become available" loop waits for
// status&0xF0==0x80 specifically, a bit this file never set --
// wondertang/sd_reader.sv's own `card_stat` port is a raw internal FSM
// state number (0-18), not a ready/not-ready flag, and returning a bare
// 0x00 (or that raw state truncated to 4 bits) never satisfies it. Fixed:
// sdc_mcu_read.v's STATUS response now carries a real card_ready bit
// (rtl/rom_sdc_loader.v's own sd_card_ready output, `engine_state !=
// E_INIT` -- already naturally sticky) in the position sdc_init() checks.
// #31, 2026-09-23, repurposed again: the flash-boot RTL and the OSD/video
// pipeline are both confirmed byte-identical to the last confirmed-working
// baseline (diffed against a84a0b3, see RESUME_HERE.md) and a clean, healthy-
// margin rebuild still black-screens real hardware -- rung 2 exhausted, per
// this project's own established pattern (#32's own history) the next real
// step is a live capture, not a fourth RTL theory. Reuses #14/#40's own
// existing clk_sys sticky debug latches (~line 3090 on) rather than adding
// new ones -- does the CPU ever fetch ROM at all, is the reset vector served
// correctly and with the right byte, is ROM content correct at three more
// checkpoints (mism_00/1F/10/20), does the CPU ever write RAM or see VBlank/
// a VDC IRQ, and is boot still stuck in the flash-copy phase right now
// (dbg_loading). dbg_osd_diff_seen (declared at its own boundary-only tap,
// ~line 1934, right after osd_rgb) answers the other half: is the OSD
// compositor covering the picture with something, independent of F12.
// Plain 2-flop resync into this bus's own clk_ram domain for everything --
// clk_sys is a divided/phase-related derivative of clk_ram (same rpll_inst),
// not guaranteed hazard-free to sample raw, same discipline this same day's
// card_ready crossing used. Reverted cleanly back to #130's own bus above
// this comment block once this round's real question is answered.
wire [20:0] dbg_flashboot_d = { any_fetch_seen, vec_addr_seen, vec_rdy_seen,
                                 vec_byte, reset_vec_ok, above8k_seen,
                                 mism_00, mism_1F, mism_10, mism_20,
                                 ram_write_seen, vbl_seen, vdc_irq_seen,
                                 dbg_loading };
reg [20:0] dbg_flashboot_sync1 = 0, dbg_flashboot_sync2 = 0;
reg        dbg_osd_diff_seen_sync1 = 0, dbg_osd_diff_seen_sync2 = 0;
always @(posedge clk_ram) begin
    dbg_flashboot_sync1     <= dbg_flashboot_d;
    dbg_flashboot_sync2     <= dbg_flashboot_sync1;
    dbg_osd_diff_seen_sync1 <= dbg_osd_diff_seen;
    dbg_osd_diff_seen_sync2 <= dbg_osd_diff_seen_sync1;
end

// #31 round 3, 2026-09-23: round 2 proved the CPU fetches/executes ROM
// correctly (any_fetch_seen/vec_*/reset_vec_ok/above8k_seen all lit, no
// mism_* content fault) but vbl_seen AND ram_write_seen are BOTH dark --
// the CPU never writes work RAM and a full VBlank never completes. That
// leaves two very different real causes still unseparated: the CPU could
// be stalled upstream of ANY write at all (never reaches the memory-slot
// arbiter, or executes pure read/branch code this whole time), or it could
// genuinely be programming the VDC/VCE (register selects, port writes)
// without those writes ever reaching work RAM specifically, while VDC's
// own vblank generation independently never toggles for an unrelated
// reason. Round 3 answers which, at ZERO new logic cost: every signal
// below is an EXISTING sticky latch (~line 3135 on, #14/#40 vintage) that
// was never wired into a capture bus before now -- this is a rewire, not
// new instrumentation. One real thing to watch for while reading results:
// this file's own round-4 history (~line 3327) once found o_vdc_irq_n/
// o_irq_vbl/o_vdc_wr/o_vdc_wr_a with ZERO real drivers, a dead-wire fault
// that made vdc_written/irq_vbl_s/vce_written latch constant 0 for reasons
// having nothing to do with the CPU. Round 2 already proved o_vdc_irq_n is
// NOT dead now (vdc_irq_seen lit for real) -- but o_vdc_wr/o_vce_wr/
// o_irq_vbl are separate wires and that specific PA2091 was never
// reconfirmed fixed for them. If vdc_written/vce_written/irq_vbl_s all
// come back dark while ar_nonzero_seen/any_wr_seen are lit (CPU clearly
// writing SOMEWHERE), treat that as a live candidate for the same old
// dead-wire class, not a new finding about CPU behaviour -- check the
// pce_top instantiation's own port list before trusting a dark reading
// here at face value.
//
//   any_wr_seen       the CPU issues a write instruction to ANYTHING, any
//                      address. Dark here voids every reading below it --
//                      the CPU is not storing anywhere, full stop.
//   ram_sel_seen       MPR1 was ever set to $F8 (work RAM page selected).
//                      Dark + any_wr_seen lit -- writes are going somewhere
//                      that is not work RAM (zero page under a different
//                      MPR, or straight to hardware ports).
//   ar_nonzero_seen /
//   ar2_seen           the VDC address register was ever written at all /
//                       ever selected exactly register 2 (VRAM data port)
//                       -- the CPU attempting to program the VDC.
//   cpuwr_pend_seen    a VRAM write was actually ACCEPTED by the VDC (not
//                      just requested) -- separates "selected the register"
//                      from "the write really landed".
//   vce_written /
//   vdc_written        direct write-strobe taps on o_vce_wr / o_vdc_wr --
//                      see the dead-wire caution above before trusting a
//                      dark reading alone.
//   irq_vbl_s          sticky o_irq_vbl (the VDC's own interrupt-flag-level
//                      vblank signal) -- if this is LIT while vbl_seen
//                      (the o_vdisp falling-edge detector, round 2) stays
//                      DARK, the two disagree: a real, narrow lead pointing
//                      at o_vdisp specifically rather than VDC vblank
//                      generation as a whole.
//   slot_cpu_seen      WAS the memory-arbitration slot-machine tap -- o_slot_cpu
//                      is a confirmed dead wire (see the correction above
//                      o_vdc_irq_n's declaration), so this bit position is
//                      REPURPOSED, round 6: core_ran, the sticky "was
//                      reset_n ever high" latch (~line 2350) -- answers
//                      round 5's own "never reaching/completing the boot
//                      prologue" candidate directly: dark here across the
//                      whole capture means reset_n has never once gone high.
//   ie_any_s           WAS the "CPU ever enables interrupts" tap -- o_cr_ie_vc/
//                      o_cr_ie_rc are ALSO confirmed dead wires (round 6's own
//                      correction, see above). REPURPOSED, round 6:
//                      any_wr_real_seen, driven by the new, genuinely-wired
//                      DBG_CPU_WR port (pce_top_extram.vhd) -- CPU_CE and not
//                      CPU_WR_N, any address. THIS is the real replacement
//                      for any_wr_seen (still in this bus, still dead, kept
//                      for continuity only -- see any_wr_seen's own
//                      declaration comment).
//   bank_or[4:0]       sticky OR of every ROM bank (o_rom_a[17:13]) ever
//                      addressed -- which banks the CPU has actually
//                      reached, finer-grained than above8k_seen's single
//                      bit, for free (already computed, never captured).
//   ar_or[4:0]         DEAD -- o_ar has zero drivers (round 6 correction).
//                      Kept in the bus only so its bit position doesn't
//                      shift every other field's meaning; do not trust it.
//   irq_vbl_s / vdc_written / vce_written / cpuwr_pend_seen
//                      ALL confirmed dead (o_irq_vbl/o_vdc_wr/o_vce_wr/
//                      o_cpuwr_pend all unconnected -- checked directly
//                      against the real pce_top port list, same
//                      correction class as slot_cpu_seen/ie_any_s round 6
//                      already repurposed). REPURPOSED, round 10:
//                      sdc_core_rw_want_ever_seen / _irq_ever_seen /
//                      _reply_ever_seen / sdc_load_done_ever_seen -- the
//                      real hardware trace for Dennis's own "OSD crashes,
//                      never comes back" report, see those regs' own
//                      declaration comment for the full reasoning.
wire [19:0] dbg_vdcprobe_d = { ar_or, bank_or, any_wr_real_seen, core_ran,
                                sdc_core_rw_want_ever_seen, sdc_core_rw_irq_ever_seen, sdc_core_rw_reply_ever_seen,
                                sdc_load_done_ever_seen, ar2_seen, ar_nonzero_seen,
                                ram_sel_seen, any_wr_seen };
reg [19:0] dbg_vdcprobe_sync1 = 0, dbg_vdcprobe_sync2 = 0;
always @(posedge clk_ram) begin
    dbg_vdcprobe_sync1 <= dbg_vdcprobe_d;
    dbg_vdcprobe_sync2 <= dbg_vdcprobe_sync1;
end

// #31 round 4, 2026-09-23: round 3's own follow-up code read (RESUME_HERE.md,
// the "CORRECTION" entry right above round 3's own) found vbl_seen's source,
// o_vdisp, has had ZERO drivers anywhere in rtl/ since the 2026-09-01 VDC
// diagnostic-port removal -- vbl_seen has never been real evidence VBlank
// fails, on ANY build, not just this ticket's regression. The REAL vblank
// signal, o_video_vbl (the actual VIDEO_VBL port), is proven working by this
// file's own much older comment two screens up ("VIDEO_VBL from the VCE does
// work -- it is what draws the border") and already has a live edge
// detector on it (vbl_d, ~line 3047) -- just never wired into a capture bus.
// One new bit, reusing that existing vbl_d register (not a new tap): does
// o_video_vbl ever CHANGE at all (either edge), the whole capture window.
// Toggle, not a single edge direction, so a build that starts mid-blank
// cannot be missed by asking for the wrong polarity first.
reg video_vbl_toggle_seen = 0;
always @(posedge clk_sys)
    if (!loading && (o_video_vbl != vbl_d)) video_vbl_toggle_seen <= 1'b1;
reg video_vbl_toggle_seen_sync1 = 0, video_vbl_toggle_seen_sync2 = 0;
always @(posedge clk_ram) begin
    video_vbl_toggle_seen_sync1 <= video_vbl_toggle_seen;
    video_vbl_toggle_seen_sync2 <= video_vbl_toggle_seen_sync1;
end

// #31 round 5, 2026-09-23: round 4 disproved the video-timing theory for
// real (video_vbl_toggle_seen=1, 30/30 samples) -- the open question is now
// squarely why the CPU never writes anywhere (any_wr_seen=0, round 3) despite
// visibly executing across multiple banks (bank_or=0x07). Is that real
// forward-progressing boot code that just hasn't reached a write yet, or a
// tight stall loop revisiting a small address range? `fetches` (~line 3251,
// += 1 on every o_rom_a CHANGE, i.e. counts real forward motion, not just
// activity -- a loop of 2-3 instructions still advances this every pass)
// already exists and has never been wired into a capture bus. Captured
// RAW (not sticky) -- round 4/round 3's untriggered 30-sample poll, 500ms
// apart, already gives a real time series for free: if this value keeps
// changing sample-to-sample across the whole 15s, the CPU is still making
// forward progress the entire window (a stall loop revisiting a SMALL fixed
// range still changes this counter every pass, but a HALT or a true infinite
// tight loop over 1-2 addresses would plateau it -- read the low bits'
// PATTERN across samples, not a single dark/lit verdict). Lower 14 bits only
// (fits the bus's own remaining spare width) -- wraps mod 16384, which only
// matters if consecutive samples land on the exact same low-14 value by
// coincidence after wrapping; at real clk_sys fetch rates over a 500ms gap
// that is not a realistic collision to worry about.
reg [13:0] dbg_fetches_sync1 = 0, dbg_fetches_sync2 = 0;
always @(posedge clk_ram) begin
    dbg_fetches_sync1 <= fetches[13:0];
    dbg_fetches_sync2 <= dbg_fetches_sync1;
end

// #31 round 6, 2026-09-23: dbg_vdcprobe_d's own local bit 8 (was
// slot_cpu_seen) and bit 9 (was ie_any_s) are repurposed in place -- core_ran
// and any_wr_real_seen, see the comments at dbg_vdcprobe_d's own declaration
// above. Bus width UNCHANGED (still 58 bits) -- a correction to what two
// existing dead bits mean, not new instrumentation cost.
// #32, 2026-09-27: temporary repurpose of this bus (tools/jcapture/
// round32_pad.tcl) settled the D-pad question with zero interpretation
// after two RTL guesses chased from Dennis's own verbal descriptions
// produced mutually-inconsistent reports. Real finding: this controller's
// D-pad nibble is rotated by one bit position (Up->bit2, Down->bit1,
// Left->bit0, Right->bit3 by elimination) -- fixed in joypad_inst below.
// joystick0_console[2]/[3] fired cleanly on Select/Run, exactly matching
// this file's own existing wiring -- no RTL change needed there, the
// earlier "doesn't work" report was against the pre-fix firmware.
// Reverted back to the #31 flash-boot packing now that this round's real
// question is answered, same discipline as every round before it.
// #32, 2026-09-28: JCAP_PAD=1 swaps the whole bus for the two pad bytes the
// companion delivers, read by tools/jcapture/round32b_held.tcl with ONE named
// button held for the whole window (Start / Select / nothing) -- does
// joystick0_console[3] ever arrive on silicon with Start held? Same field
// order round32_pad.tcl already reads. 0 = the flash-boot bus below.
localparam JCAP_PAD = 0;   // #147: pad capture off -- back to the #31 flash-boot bus for the shipping build
// #32 round 2 (same day): USB Start held reads console=0x08 40/40 at the
// FPGA, yet the game ignores it while S2 (same pad_run OR) works. So the
// bus now also carries what the CPU side sees: pad_run_w, s2_pressed,
// JOY_OUT[1:0], the live JOY_IN nibble, and the JOY_IN nibble latched on the
// last clk_sys cycle SEL was 0 (buttons phase: bit3 = Run, active low).
reg [3:0] dbg_btn_nib = 4'hF;
always @(posedge clk_sys) if (!o_joy_out[0]) dbg_btn_nib <= joypad_joy_in;
wire [11:0] dbg_cpu_d = { dbg_btn_nib, joypad_joy_in, o_joy_out, s2_pressed, pad_run_w };
reg [11:0] dbg_cpu_sync1 = 0, dbg_cpu_sync2 = 0;
always @(posedge clk_ram) begin
    dbg_cpu_sync1 <= dbg_cpu_d;
    dbg_cpu_sync2 <= dbg_cpu_sync1;
end
reg [7:0] dbg_joy_sync1 = 0, dbg_joy_sync2 = 0;
reg [7:0] dbg_con_sync1 = 0, dbg_con_sync2 = 0;
always @(posedge clk_ram) begin
    dbg_joy_sync1 <= joystick0;
    dbg_joy_sync2 <= dbg_joy_sync1;
    dbg_con_sync1 <= joystick0_console;
    dbg_con_sync2 <= dbg_con_sync1;
end

wire [57:0] jcapture_d = JCAP_PAD ?
                          { 29'd0,                        // [57:29] unused
                            dbg_cpu_sync2,                // [28:17] {btn_nib, joy_in, joy_out, s2, pad_run}
                            dbg_con_sync2,                // [16:9]  joystick0_console
                            dbg_joy_sync2,                // [8:1]   joystick0
                            pll_locked } :                // [0]
                          { dbg_fetches_sync2,           // [57:44] fetches[13:0], RAW -- read as a series across samples
                            video_vbl_toggle_seen_sync2, // [43]    REAL VBlank ever toggled
                            dbg_vdcprobe_sync2,           // [42:23] VDC/write probe, see above -- bits 18/17 now core_ran/any_wr_real_seen
                            dbg_osd_diff_seen_sync2,      // [22]    OSD ever drew over the picture
                            dbg_flashboot_sync2,          // [21:1]  flash-boot health, see above
                            pll_locked };                  // [0]    basic sanity

generate
if (JCAPTURE) begin : g_jcapture
    jcapture #(
        .capturewidth(58),
        .capturedepth(10),
        // triggerwidth left at its default (== capturewidth) deliberately:
        // #129's earlier bus narrowed this to 3 and hit an unexplained
        // real-hardware trigger contradiction (armed instantly regardless
        // of the actual signal, every time) that widening back to default
        // did NOT fix either -- the trigger mechanism itself is not
        // trusted right now, so this bus doesn't spend effort tuning it.
        // Use untriggered jcapture_cmd_sample polling instead (see the
        // block comment above).
        .userwidth(1)
    ) jcapture_probe (
        .clk            (clk_ram),
        .reset_n        (sys_rst_n),
        .stb            (1'b1),
        .capture_d      (jcapture_d),
        .trigger_match  (jcap_trigger_match),
        .user_ir        (jcap_user_ir),
        .user_ir_update (jcap_user_ir_update),
        .user_d         (1'd0),
        .user_q         (jcap_user_q),
        .user_update    (jcap_user_update)
    );
end
endgenerate

// ---------------------------------------------------------------------------
// GAO TAPS round 5 -- ONE question: why does pce_sdram_ctrl.cstate never leave
// C_IDLE, and why did a trigger on `g_ram_req == 1` never fire in the analyzer?
//
// C_IDLE only advances on `if (ram_req && mem_ready)`. So capture BOTH, plus
// the loader state read a different way (round 4's g_ldst gave S_FETCH while
// g_ram_req read 0 -- FSM-impossible, so one of those taps is unreliable), the
// raw CPU read strobe, the sync pulse the arbiter gates on, and the arbiter's
// own yield/pending/chipset-slot state.
//
// **DEDUP RULE (round 4's lesson):** a new `reg X <= sig` merges with any other
// same-clock reg holding the identical expression, and GAO loses the name. So
// every round-5 tap is either a COUNTER (`+= sig`, a magnitude nothing else
// holds) or a one-hot state DECODE (`== const`, a distinct boolean). No raw
// copies. mem_ready / ram_req / o_rom_rd / mem_sync / vram_clearing are all
// counted; loader.state and mem_cstate are decoded.
reg [7:0] g5_memrdycnt;   // += mem_ready       -- flat 0 = never ready
reg [7:0] g5_ramreqcnt;   // += ram_req         -- flat 0 = loader never asks
reg [7:0] g5_romrdcnt ;   // += o_rom_rd        -- flat 0 = CPU never fetches
reg [7:0] g5_synccnt  ;   // += mem_sync        -- flat 0 = arbiter never gets a slot
reg [7:0] g5_vclrcnt  ;   // += vram_clearing   -- still clearing VRAM?
reg       g5_srun     ;   // rom_loader.state == S_RUN     (3'd4)
reg       g5_sfetch   ;   // rom_loader.state == S_FETCH   (3'd5)
reg       g5_sfetchd  ;   // rom_loader.state == S_FETCHED (3'd6)
reg       g5_cidle    ;   // mem_cstate == C_IDLE (3'd0)
reg       g5_crd1     ;   // mem_cstate == C_RD1  (3'd3)
reg       g5_yield    ;   // pce_sdram_ctrl.yield_next
reg       g5_cpupend  ;   // pce_sdram_ctrl.cpu_pending
reg       g5_chcs     ;   // pce_sdram_ctrl.ch_cs  -- chipset holds the slot
always @(posedge clk_sys) begin
    g5_memrdycnt <= g5_memrdycnt + {7'd0, mem_ready};
    g5_ramreqcnt <= g5_ramreqcnt + {7'd0, ram_req};
    g5_romrdcnt  <= g5_romrdcnt  + {7'd0, o_rom_rd};
    g5_synccnt   <= g5_synccnt   + {7'd0, mem_sync};
    g5_vclrcnt   <= g5_vclrcnt   + {7'd0, vram_clearing};
    g5_srun      <= (loader.state == 3'd4);
    g5_sfetch    <= (loader.state == 3'd5);
    g5_sfetchd   <= (loader.state == 3'd6);
    g5_cidle     <= (mem_cstate == 3'd0);
    g5_crd1      <= (mem_cstate == 3'd3);
    g5_yield     <= memory.yield_next;
    g5_cpupend   <= memory.cpu_pending;
    g5_chcs      <= memory.ch_cs;
end

// ---------------------------------------------------------------------------
// GAO TAPS round 6 -- observe `sync` IN ITS OWN CLOCK DOMAIN.
//
// Round 5's g5_synccnt counted `mem_sync` on clk_sys. But `pce_sdram_ctrl`'s
// `sync` is a 1-cycle pulse in the clk_ram / clk_108m domain (`dot_d` is
// registered on clk_108m). At ~150 MHz clk_ram vs ~44 MHz clk_sys that pulse is
// ~3x narrower than a clk_sys period, so g5_synccnt reads 0 whether `sync`
// pulses or is dead. Round 5's "sync is dead" and the frp_* fix built on it are
// therefore BOTH unconfirmed. These taps run on clk_ram and are sticky /
// slow-beat, so the clk_sys GAO capture reads them without a domain hazard.
reg       g6_sync_seen  = 1'b0;  // sticky: `sync` has pulsed >=1 since reset -- THE answer
reg       g6_p2ack_seen = 1'b0;  // sticky: sdram.sv's p2_ack has toggled -- a CPU-port read completed
reg       g6_p2ack_d    = 1'b0;
reg [7:0] g6_sync_div   = 8'd0;  // clk_ram accumulator of `sync`
reg       g6_sync_beat  = 1'b0;  // toggles every 256 sync pulses -> ~20 kHz if sync ~5 MHz: safe on clk_sys
always @(posedge clk_ram or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
        g6_sync_seen  <= 1'b0;
        g6_p2ack_seen <= 1'b0;
        g6_p2ack_d    <= 1'b0;
        g6_sync_div   <= 8'd0;
        g6_sync_beat  <= 1'b0;
    end else begin
        if (mem_sync)                g6_sync_seen <= 1'b1;
        g6_sync_div <= g6_sync_div + {7'd0, mem_sync};
        if (mem_sync && g6_sync_div == 8'hFF) g6_sync_beat <= ~g6_sync_beat;
        g6_p2ack_d  <= mem_p2ack;
        if (mem_p2ack != g6_p2ack_d) g6_p2ack_seen <= 1'b1;
    end
end

// ---------------------------------------------------------------------------
// GAO TAP round 7 -- is the CPU being fed the RIGHT BYTES?
// Round 6: sync / p2ack are fine, but the loader parks in S_RUN with a cache
// hit and o_rom_a[15:6]=0 -- the CPU is stuck in the first 64 bytes, or looping
// there on garbage. Round 7 recaptures the FULL o_rom_a (g_romahi+g_roma+
// g_romalo, all pre-existing) + g_romdo + the whole cache line, so the served
// bytes can be diffed against game.pce. Only new tap: line_data's high 24 bits
// (g_linedat already carries [7:0]). loader.line_data[31:8] -- distinct source,
// nothing else copies it.
reg [23:0] g7_linedat_hi;
always @(posedge clk_sys) g7_linedat_hi <= loader.line_data[31:8];

// GAO TAPS round 10 -- WATCH THE LOADER WRITE $0138 ONTO THE SDRAM BUS (#75).
// Flash is byte-perfect (#78) and tb_romload (DQM-enforced) reads $0138 back
// correct, so the masked-write LOGIC is sound. This build also restores
// WORD_WRITE(1). One capture answers it:
//   * g_romdo at $0138 (round-4 tap) reads $01  -> WORD_WRITE regression was it.
//   * still $CC -> read these: does the loader present the right word, does the
//     controller mask it right, does sdram.sv drive the right value?
// **Round 10a (`0fa440f`) FAILED as a live trigger:** the ROM copy finishes
// ~5 ms into boot; the GAO analyzer doesn't re-arm until ~50 ms after a
// power-cycle, so `g10_wr0138` (the one-shot S_WRITE at `$0138`) is always
// missed. A forced capture (`pcehero_nanoForce_core0.csv`) shows the loader
// already in S_RUN. **Round 10b: LATCH the `$0138` write into flops and trigger
// on the sticky `g10_seen`** -- it stays high once the write has happened, so
// the trigger fires immediately whenever the analyzer arms, and the latched
// `g10_*_l` values hold what was written. The window (trigger_pos 64, 1024
// deep) then also shows the live CPU via the round-4 `g_romdo` / `o_rom_a`
// taps: is the boot past `$E231` now?
//
// Attempt 1 also errored 7 constant-folded bits under WORD_WRITE(1)
// (`p2_ds` == 00, `O_sdram_dqm` determined by `ram_addr[1]`, `ram_addr[0]` == 0)
// -- those stay dropped.
//
// **Round 11 (hold restored, WORD_WRITE back to 0) errored 32 more bits
// (system32-45):** `g10_wrword_l` (all 16) -- CONFIRMED constant zero:
// `ram_din16 <= hold_word` only happens inside `if (WORD_WRITE)`, dead code
// at WORD_WRITE(0), so `hold_word`/`ram_din16` never leave their reset value.
// `g10_p2din_l` (all 16) -- not independently explained, but unplaceable
// either way; dropped rather than guessed at. `g10_sddin_l` (sdram.sv's own
// `ram_din`, what actually reaches the bus) is the decisive tap that
// survived both rounds -- kept.
reg        g10_seen;      // sticky: the loader has written $0138 since reset
reg [15:0] g10_sddin_l;   // sdram.sv's ram_din -- the value driven onto sd_data
reg [15:0] g10_dq_l;      // IO_sdram_dq[15:0]  pad readback
reg        g10_wen_n_l;   // O_sdram_wen_n at that write (active low)
reg [15:1] g10_wraddr;    // live loader ram_addr[15:1] -- bit 0 is a hardware
                          // constant 0 (S_WRITE word-aligned, S_RUN reads 4-byte
                          // aligned), no register there for GAO to place
// g10_p2we (memory.p2_we) dropped 2026-09-16, #112: at SDRAM_BANK2=1 ram_req/
// vram_write are forced 0 (see that localparam's own comment), so p2_we is
// provably always 0 and GowinSynthesis swept the register -- PA2091 "cannot
// find object" on GAO attach. The round-10/11 diagnostic it served (#75) has
// been closed since 2026-09-05; not replacing it under the new engine, it
// answered a question that's already answered.
always @(posedge clk_sys or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
        g10_seen <= 1'b0;
    end else begin
        g10_wraddr <= ram_addr[15:1];
        if ((loader.state == 3'd2) && (ram_addr == 23'h000138)) begin
            g10_seen     <= 1'b1;
            // updates every cycle the write holds -- the settled value wins
            g10_sddin_l  <= memory.ram.ram_din;
            g10_dq_l     <= IO_sdram_dq[15:0];
            g10_wen_n_l  <= O_sdram_wen_n;
        end
    end
end

// GAO TAP round 12 -- DOES THE LOADER EVER REACH ITS OWN COMPLETION? (#75)
// Round-11 re-arm (hold restored) never triggered on o_rom_a==$1FFE, and a
// re-arm on g_resetn never triggered either -- the loader itself never
// completes its copy+verify and never releases the core (loading never
// drops). Round 11's g10_seen (sticky, proven to fire reliably) shows it
// gets AT LEAST to byte 312/262144 (the $0138 write, inside S_COPY/S_WRITE).
// One sticky bit bisects the remaining span: does it ever reach S_VERIFY (the
// whole 262144-byte copy finished, stuck specifically on the post-copy read
// -- the class of hazard the 2026-08-30 turnaround bug also lived in, though
// that exact one is already fixed) or does it never get there (stuck
// somewhere inside the write loop itself, consistent with hold's write-
// completion handshake now being load-bearing with no timeout)? A live/level
// read can't answer this -- FORCE is documented unreliable in this tool -- so
// it has to be sticky, same reasoning as g10_seen.
reg g12_verify_seen;  // sticky: rom_loader.state has ever equalled S_VERIFY (3'd7)
always @(posedge clk_sys or negedge sys_rst_n) begin
    if (!sys_rst_n) g12_verify_seen <= 1'b0;
    else if (loader.state == 3'd7) g12_verify_seen <= 1'b1;
end

// GAO TAP round 13 -- round 12's capture answered the question and then some.
// g12_verify_seen FIRED, and in the same window g_ldst read a constant 4
// (S_RUN) and g_loading a constant 0 for the entire 1024us -- the loader
// completes fine, reaches S_RUN, and drops `loading`. But g_resetn read a
// constant 0 in the SAME window (consistent with M1's clean multi-power-cycle
// negative: the core never leaves reset, over several SECONDS, not just this
// 1024us snapshot). So the loader was never the hang -- something AFTER it is.
//
// `reset_n = sys_rst_n & ~loading & ~vram_clearing & ~s1_core_rst` (line 315).
// `s1_db` inits to 1 (released) so `s1_core_rst` is inactive by default --
// not a live candidate. `vram_clearing = ~vclr_cnt[15] & ~loading`:
// once loading drops, a 16-bit counter must reach 32768 (bit 15), one step per
// `mem_sync_tick` (the controller's failsafe-backed sync, #24/#86), ~6-12 ms.
// In theory nothing gates it once `loading` is 0.
// Untested -- `vclr_cnt` itself has never been a GAO tap (only `g5_vclrcnt`,
// a boolean activity counter of `vram_clearing`, exists, and that answers a
// different question). One wire-through copy, same pattern as every other
// `g_* <= existing_reg` tap in this file (g_ldst, g_resetn, g_loading, ...) --
// not a dedup risk, `vclr_cnt`'s own recurrence is `vclr_cnt <= vclr_cnt + 1`,
// a different expression.
reg [15:0] g13_vclrcnt;   // live copy of vclr_cnt -- bit 15 set = clear done
always @(posedge clk_sys) g13_vclrcnt <= vclr_cnt;

// GAO TAP round 14 -- round 13's capture answered its question too: g13_vclrcnt
// read a constant 32768 (bit 15 set, clear DONE) for the whole window. So
// `reset_n = sys_rst_n & ~loading & ~vram_clearing & ~s1_core_rst` has THREE
// of its four terms now directly measured true (sys_rst_n=1, inferred from
// g10_seen/g12_verify_seen both being set -- both gate on `!sys_rst_n`;
// loading=0 direct; vram_clearing=0 from g13_vclrcnt). By elimination
// `s1_core_rst` must be the one holding `reset_n` low. That is an inference,
// not a measurement -- Rule minus-two says measure it rather than trust the
// elimination, so one more bit: `s1_db` (`s1_core_rst = ~s1_db`) had no
// GAO tap. Confirms whether S1's debounced level really reads "held" on
// silicon, or whether the elimination missed something.
reg g14_s1db;   // live copy of s1_db -- 0 means s1_core_rst is holding reset_n low
always @(posedge clk_sys) g14_s1db <= s1_db;

// GAO TAP round 15 -- DOES THE S1 PIN ITSELF EVER GLITCH LOW? (#75, 2026-09-05)
// Outside review (Dennis, Gemini, non-leading brief) refuted the round-14 fix's
// premise on the debounce's own arithmetic and raised a live, UNTESTED
// hypothesis in its place: the weak internal pull-up on pin 88 losing against
// switching noise during the ROM copy, which `hold` (#75) lengthened ~68%.
// Correlation, also untested: rounds 8b/9 (pre-hold) released the core every
// time; rounds 12-14 (post-hold) never do.
//
// A single 1024-sample window (~22 us at this clk_sys) cannot span the whole
// copy (tens of ms) to catch an intermittent glitch directly -- same
// resolution problem as the #76 $0164 window. So these are STICKY, same
// reasoning as every other round-10-onward tap: "did this ever happen",
// not "what does it look like right now".
reg g15_pin_low_seen;          // sticky: s1_sync[2] has read 0 at all, ever
reg g15_pin_low_during_copy;   // sticky: s1_sync[2] read 0 while loading was high
always @(posedge clk_sys or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
        g15_pin_low_seen        <= 1'b0;
        g15_pin_low_during_copy <= 1'b0;
    end else begin
        if (!s1_sync[2]) g15_pin_low_seen <= 1'b1;
        if (!s1_sync[2] && loading) g15_pin_low_during_copy <= 1'b1;
    end
end

// GAO TAP round 16 -- DOES THE VDC WRITE VRAM AT ALL? (#11, Stage 3 starts
// 2026-09-05.) Stage 2 is closed: the CPU boots and runs real code, and the
// screen now shows structured, changing tile-shaped content for the first
// time (RESUME_HERE 2026-09-05) -- strong indirect evidence VRAM is being
// written dynamically, but indirect: #11's own closing evidence line says a
// screen photo does not count, only "a VRAM write seen on the clean
// instrument, not a sticky lamp."
//
// The existing `vram_written` reg (line ~2188) IS that sticky lamp -- LED-era
// code, no LED assigned to it any more, so it has zero fanout and Gowin will
// strip it under synthesis; tapping it would silently read a dead constant
// zero, the exact round-4 PA2091 mistake (`o_vdc_irq_n` etc., see that note)
// repeated. So this taps `o_vram0_we` itself, fresh, same sticky-since-reset
// pattern as every round-10-onward tap (`g10_seen`, `g12_verify_seen`,
// `g15_pin_low_seen`): this board drops JTAG on every power-cycle, so a
// live/level read can't be trusted to still be armed when the event happens
// -- only a sticky bit reliably answers "did this ever happen since reset".
//
// `o_vram0_we` is the VDC's own write strobe, straight off the huc6270
// instance -- it means "the VDC attempted a VRAM write" regardless of where
// that write is then routed. Current config is `VRAM_BRAM = 0` (line 637),
// so it goes to `pce_sdram_ctrl`'s chipset port via `vram_we_r`; the
// `if (VRAM_BRAM)` block at line ~670 (`vram_mem`) is not elaborated. Either
// way the strobe is the same signal. It is distinct from `vram_clearing`'s
// own held-high `vram_write` (line 857) -- that is the boot-time SDRAM clear
// pass driving the port directly, not the VDC. `o_vram0_we` is already tapped
// as a counter (`g_vramwecnt`, round 4) but never as a sticky "ever" bit.
// `!loading` guard matches `g_vramwecnt`'s and `vram_written`'s own framing:
// writes during the boot copy aren't in question, only writes once the core
// is running.
reg g16_vramwe_seen;   // sticky: o_vram0_we has fired (post-release) since reset
always @(posedge clk_sys or negedge sys_rst_n) begin
    if (!sys_rst_n) g16_vramwe_seen <= 1'b0;
    else if (!loading && o_vram0_we) g16_vramwe_seen <= 1'b1;
end

// GAO TAP round 17 -- HOW MANY VRAM WRITES? THE FLOOD. (#12, Stage 3.)
// #11 closed 2026-09-05: `o_vram0_we` fires post-release on 5/5 boots (sticky
// `g16_vramwe_seen`). That is "at least one write". #12 asks the next question
// with per-boot rigour: is the VDC *flooding* VRAM (a healthy boot uploads on
// the order of 196,608 words -- tiles, palettes, SATB) or does it manage only
// a handful before it stalls? The bar for this ladder rung is >= 4096 counted
// writes.
//
// `g_vramwecnt` (round 4) counts this same strobe but is only 8 bits -- it
// wraps at 256 and cannot tell 4096 from 196,608. This is the identical
// strobe and `!loading` guard in an 18-bit SATURATING counter: a read of
// 0x3FFFF (262143) means "flood, counter pinned"; any value below that is the
// real write count. Accumulate-from-reset / never-clear, the same pattern as
// every round-10-onward tap (`g10_seen`, `g12_verify_seen`, `g16_vramwe_seen`):
// this board drops JTAG on every power-cycle, so the analyzer arms ~100+ ms
// after boot and reads an accumulated value rather than sampling a live rate.
// Distinct expression from `g_vramwecnt` (8-bit, unconditional add, no
// `!loading` guard, no saturation, sync reset) so the round-4 netlist-merge
// dedup trap does not apply -- nothing else increments an 18-bit saturating
// counter on `!loading & o_vram0_we`.
reg [17:0] g17_vramwecnt;   // saturating count of (!loading & o_vram0_we) since reset
always @(posedge clk_sys or negedge sys_rst_n) begin
    if (!sys_rst_n)
        g17_vramwecnt <= 18'd0;
    else if (!loading && o_vram0_we && ~&g17_vramwecnt)
        g17_vramwecnt <= g17_vramwecnt + 1'b1;
end

// GAO TAPS round 18 -- VDC REGISTER-INIT + BG-FETCH ON THE TUNED CHIPSET PATH
// (#87, Stage 3). Design: docs/captures/r18_plan.md.
//
// #12 closed 2026-09-05: the VDC floods VRAM (g17_vramwecnt pinned at 0x3FFFF
// on 3/3 boots). So the VDC writes -- but the screen is still garbled. #87 asks
// the one class of question sim cannot answer (pce_tb.vhd freezes in the VRAM
// clear, before a drawn screen): on real silicon at real timing, do the 12
// golden VDC register writes (docs/captures/stage3_golden.md S1) land in order,
// and does the BG/BAT fetch stream sweep VRAM $0000..$07FF -- not the untouched
// $6800..$7FFF garbage region.
//
// Part (a): re-register the five pce_top DBG_VDC_* ports here (the `g_* <=
// existing_reg` idiom -- pce_top already did the decode + sticky work off its
// own local CPU bus). Plain clk_sys copies; the pce_top side is reset by RESET
// (held high through load + VRAM clear) so armax/initdone are already per-boot.
reg  [4:0] g18_vdc_ar;
reg  [7:0] g18_vdc_wdata;
reg        g18_vdc_wstb;
reg  [4:0] g18_vdc_armax;
reg        g18_vdc_initdone;
always @(posedge clk_sys) begin
    g18_vdc_ar       <= w_dbg_vdc_ar;
    g18_vdc_wdata    <= w_dbg_vdc_wdata;
    g18_vdc_wstb     <= w_dbg_vdc_wstb;
    g18_vdc_armax    <= w_dbg_vdc_armax;
    g18_vdc_initdone <= w_dbg_vdc_initdone;
end

// Part (b): the VDC RAM_A (BG/BAT) fetch-address stream. `o_vram0_a` /
// `o_vram0_rd` are already at this level -- zero new ports. Gated on
// `o_vram0_rd` so the expression is distinct from the live `vram_addr_r <=
// o_vram0_a[14:0]` copy at line ~638 (the round-4 dedup trap: a raw
// `reg <= o_vram0_a` could merge with it -- here it is gated and in an
// async-reset block, so it will not). Holds the last fetch address between
// reads -- a staircase diffable against stage3_golden.md S2
// ("concentrated at $0000, flat across $0800..$5800, zero at $6800..$7FFF").
// WIDTH 15, not 16: `VRAM0_RD <= VRAM0_READ and not VRAM0_ADDR(15)`
// (pce_top_extram.vhd:515), so `o_vram0_a[15]` is provably 0 on every sampled
// cycle. A 16-bit tap makes bit 15 a synth-pruned constant that the GAO
// netlist-merge then cannot find -> build fails (round-18 attempt 1, 392d269).
// VRAM is a 15-bit ($0000..$7FFF) space; bit 15 carries no information here.
reg [14:0] g18_ramA;            // last address fetched while o_vram0_rd
reg        g18_ramA_bat_seen;   // sticky: a fetch in $0000..$07FF (BAT) happened
reg        g18_ramA_hi_seen;    // sticky: a fetch in $6800..$7FFF -- SHOULD stay 0
reg [14:0] g18_ramA_max;        // sticky max fetch address
always @(posedge clk_sys or negedge sys_rst_n) begin
    if (!sys_rst_n) begin
        g18_ramA          <= 15'd0;
        g18_ramA_bat_seen <= 1'b0;
        g18_ramA_hi_seen  <= 1'b0;
        g18_ramA_max      <= 15'd0;
    end else if (!loading && o_vram0_rd) begin
        g18_ramA <= o_vram0_a[14:0];
        if (o_vram0_a[14:0] <  15'h0800)           g18_ramA_bat_seen <= 1'b1;
        if (o_vram0_a[14:0] >= 15'h6800)           g18_ramA_hi_seen  <= 1'b1;
        if (o_vram0_a[14:0] >  g18_ramA_max)       g18_ramA_max      <= o_vram0_a[14:0];
    end
end

// GAO TAPS round 19 -- #34: does `sample_buffer_ready`'s real PSG data/CDC
// chain (internal to the borrowed packet_picker.sv, per the "never instrument
// a borrowed module" rule -- roles/design.md) ever actually fire on real
// silicon.  docs/captures/r19_plan.md.  Six synthesis-side theories (builds
// 53-59) exhausted every candidate reachable by reading our own RTL; this is
// the one remaining "did our thing actually happen" question, which the
// source ladder routes to an instrument, not another synthesis guess.
//
// dbg_hb0_acr_seen / dbg_hb0_audio_seen (pce_hdmi_di.v) are sticky, clk_pixel
// domain, single-bit LEVEL flags (set-only, never cleared) -- a plain 2-FF
// synchronizer into clk_sys is the standard, sufficient CDC for a level
// (no data payload, no edge-arrival-time requirement).
reg g19_acr_seen_m   = 1'b0, g19_acr_seen   = 1'b0;
reg g19_audio_seen_m = 1'b0, g19_audio_seen = 1'b0;
always @(posedge clk_sys) begin
    g19_acr_seen_m   <= dbg_hb0_acr_seen;    g19_acr_seen   <= g19_acr_seen_m;
    g19_audio_seen_m <= dbg_hb0_audio_seen;  g19_audio_seen <= g19_audio_seen_m;
end

// Root-level self-check, one layer more fundamental than g19_acr_seen: is the
// `clk_audio` register (the phase-accumulator MSB, ~1029 above) toggling at
// all.  If g19_acr_seen=1 this is implied (audio_clock_regeneration_packet's
// own counter is clk_audio-clocked), but a direct tap removes that inference
// step -- a dark g19_acr_seen with THIS also dark points at the accumulator
// itself; dark acr_seen with THIS lit points inside packet_picker.sv.
reg g19_clkaud_m = 1'b0, g19_clkaud_s = 1'b0, g19_clkaud_sd = 1'b0, g19_clkaud_toggled = 1'b0;
always @(posedge clk_sys) begin
    g19_clkaud_m  <= clk_audio;
    g19_clkaud_s  <= g19_clkaud_m;
    g19_clkaud_sd <= g19_clkaud_s;
    if (g19_clkaud_s != g19_clkaud_sd) g19_clkaud_toggled <= 1'b1;
end

// **GAO KEEP without a fast LED.** gowinsynthesis honours neither syn_keep form
// here; the only thing that keeps a tap alive is real fanout. So XOR every g_*
// into `gao_keep` and fold it into the heartbeat increment -- the heartbeat pin
// still toggles at ~1.3 Hz (it just occasionally counts by 2), nothing new
// switches fast, and every tap now feeds a real register.
//
// #121 (2026-09-30): g_ram_dw and g10_dq_l taken OUT of this list. They were
// the last readers of the SDRAM DQ pins besides the real engine: g10_dq_l
// samples IO_sdram_dq[15:0] directly (clk_sys), and g_ram_dw keeps the
// retired pce_sdram_ctrl's own sd_data_q alive through ram_dout_w (unused at
// SDRAM_BANK2=1 -- rom_loader takes rom_b2_dout_w). With 2-3 readers per DQ
// pad, Gowin cannot pack pce_sdram_bank2's sd_data_q into the IOB input
// register (default -ireg/-ioreg_in_iob, BUILD_NOTES 2026-09-15), so it sat
// in fabric at a routed distance that moves every build (#168: 3.17 ns to
// R4C15, worst -5.790). Every reference core (NanoMig sdram.sv, sdram_amr.sv)
// has exactly one reader. Both taps served #75 / #130 round 2, closed.
always @(posedge clk_sys)
    gao_keep <= ^{ g_linedat, g_linetag, g_roma, g_lvalid, g_fetching,
                   g_lhit, g_cstate, g_sdst, g_ldst, g_p2ack, g_rom_rdy,
                   g_ram_req, g_ram_busy,
                   g_romahi, g_romalo, g_romdo, g_vblcnt, g_vs, g_vramwecnt,
                   g_forceirq, g_ivec, g_resetn, g_loading,
                   g5_memrdycnt, g5_ramreqcnt, g5_romrdcnt, g5_synccnt,
                   g5_vclrcnt, g5_srun, g5_sfetch, g5_sfetchd, g5_cidle,
                   g5_crd1, g5_yield, g5_cpupend, g5_chcs,
                   g6_sync_seen, g6_p2ack_seen, g6_sync_beat, g6_sync_div,
                   g7_linedat_hi,
                   g10_seen, g10_sddin_l,
                   g10_wen_n_l, g10_wraddr,
                   g12_verify_seen, g13_vclrcnt, g14_s1db,
                   g15_pin_low_seen, g15_pin_low_during_copy,
                   g16_vramwe_seen, g17_vramwecnt,
                   g18_vdc_ar, g18_vdc_wdata, g18_vdc_wstb, g18_vdc_armax,
                   g18_vdc_initdone, g18_ramA, g18_ramA_bat_seen,
                   g18_ramA_hi_seen, g18_ramA_max,
                   g19_acr_seen, g19_audio_seen, g19_clkaud_toggled,
                   jcap_trigger_match, jcap_user_ir, jcap_user_q,
                   jcap_user_ir_update, jcap_user_update };

endmodule
