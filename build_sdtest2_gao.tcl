# PCEHeroTN - #112 GAO round 20: instrumented build of the bank-interleaved
# SDRAM engine soak harness (rtl/pcehero_sdtest2_top.v / rtl/pce_sdram_bank2.v).
#
# Same design as build_sdtest2.tcl (the LED soak that came back corrupted
# twice, BANK_WRITE_DELAY=12 and =28, docs/SDRAM_PORT.md 2026-09-15) plus
# pcehero_sdtest2.gao -- the two LED soaks falsified BANK_WRITE_DELAY as the
# (sole) cause, so the next instrument is the real SDRAM command bus and the
# engine's internal pipeline/refresh state at the moment a read comes back
# wrong, not another guessed parameter. Full plan, signal list and gate
# questions: docs/captures/r20_plan.md.
#
# rtl/pce_sdram_bank2.v and rtl/pcehero_sdtest2_top.v both carry new debug
# taps for this round (plain combinational mirrors of existing signals, no
# functional/timing change -- sim/tb_bank2.v re-ran clean after adding them,
# identical numbers to every prior PASS). Same BANK_WRITE_DELAY=28
# instantiation-site override as the last soak build (rtl/pcehero_sdtest2_top.v's
# own header) -- one variable (rule 16): only the taps are new here.
#
# Nothing needs to be in flash for this: it does not read the ROM.

set_device GW2AR-LV18QN88C8/I7 -device_version C

# --- ours -------------------------------------------------------------------
add_file rtl/pcehero_sdtest2_top.v
add_file rtl/pce_sdram_bank2.v
add_file rtl/clocks.v

add_file pcehero_sdtest2.cst
# Split from pcehero_sdtest.cst 2026-09-15 (#112 gate 1) -- identical apart
# from this top's own gao_keep_pin pin, which the old engine's top never had.
# Same scoped-down SDC as the base soak build -- GAO taps are internal
# signals, not new pins, so no SDC change is needed. See
# pcehero_sdtest.sdc's own header for why pcehero.sdc itself doesn't fit here.
add_file pcehero_sdtest.sdc

set_option -verilog_std sysv2017
set_option -synthesis_tool gowinsynthesis
add_file pcehero_sdtest2.gao
set_option -output_base_name pcehero_sdtest2_gao
set_option -top_module pcehero_sdtest2_top
set_option -rw_check_on_ram 1

# Added attempt 7 (#112 gate 1, 2026-09-15): attempt 6's clean build closed
# clk_ram at only 86.599 MHz vs the 86.400 MHz floor -- +0.199 MHz margin,
# worst Setup Path Slack +0.027 ns, critical path
# ram/sd_data_q_27_s0/Q -> gao_keep_s0/D (the 130-bit gao_keep XOR reduction
# is now the tightest cone in the design). Two orders of magnitude thinner
# than either non-GAO soak this round (129.293 / 146.105 MHz). This project's
# own precedent for exactly this situation -- a GAO build that needs the same
# headroom as its non-GAO twin to clear a floor with extra taps on top -- is
# build_nano_gao.tcl matching build_nano.tcl's placement-effort settings
# (docs/DIAGNOSTICS.md / build_nano_gao.tcl's own header). Same move here:
# this base .tcl never needed it (huge margin without GAO), so it was never
# copied in. Not a guess -- the identical fix already proven twice in this
# repo for the identical symptom.
set_option -timing_driven 1
set_option -place_option 2
set_option -route_option 2

run all
