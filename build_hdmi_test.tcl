# PCEHeroTN - phase 1.1: HDMI out with a test pattern.
#
# There is no PC Engine in this build, deliberately. It proves the display
# path -- clocks, TMDS wiring, serialiser, HDMI library -- on its own, so that
# when the VDC is connected in 1.2 a black screen has only one suspect left.
#
# 720x480p60 via hdl-util/hdmi, the same library and the same board MSXHeroTN
# drives it on. DVI_OUTPUT = 1, so no audio or packet machinery.

set_device GW2AR-LV18QN88C8/I7 -device_version C

add_file rtl/pcehero_hdmi_test_top.v
add_file rtl/clocks.v

# hdl-util/hdmi, vendored from MSXHeroTN's tn_vdp_v3_v9958
add_file source/hdmi/hdmi.sv
add_file source/hdmi/serializer.sv
add_file source/hdmi/tmds_channel.sv
add_file source/hdmi/packet_assembler.sv
add_file source/hdmi/packet_picker.sv
add_file source/hdmi/audio_clock_regeneration_packet.sv
add_file source/hdmi/audio_info_frame.sv
add_file source/hdmi/audio_sample_packet.sv
add_file source/hdmi/auxiliary_video_information_info_frame.sv
add_file source/hdmi/source_product_description_info_frame.sv

add_file pcehero_hdmi.cst
add_file pcehero_hdmi.sdc

set_option -synthesis_tool gowinsynthesis
set_option -output_base_name pcehero_hdmi_test_tangnano20k
set_option -top_module pcehero_hdmi_test_top
set_option -use_mspi_as_gpio 1
set_option -use_sspi_as_gpio 1
set_option -use_ready_as_gpio 1
set_option -use_done_as_gpio 1
set_option -rw_check_on_ram 1
set_option -verilog_std sysv2017

run all
