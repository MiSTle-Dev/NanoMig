// Agnus supplies PAL/NTSC, the long-field flag, interlace, and native raster timing to HDMI.
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/display_pal*}] -to [get_regs {hdmi/*}]
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/long_frame*}] -to [get_regs {hdmi/*}]
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/lace*}] -to [get_regs {hdmi/*}]
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/native_timing*}] -to [get_regs {hdmi/*}]

// The companion controller supplies the HDMI screen mode.
set_false_path -from [get_regs {sysctrl/system_video_screen*}] -to [get_regs {hdmi/*}]
