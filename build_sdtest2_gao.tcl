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

add_file pcehero_sdtest.cst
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

run all
