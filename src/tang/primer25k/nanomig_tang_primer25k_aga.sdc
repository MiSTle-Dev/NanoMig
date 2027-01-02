// do not edit, auto generated from:
// tang/primer25k/nanomig_common.sdc
// tang/primer25k/nanomig_tg68k.sdc
// tg68k/regfile_block_ram.sdc
// hdmi/video_mode.sdc

create_clock -name clk85 -period 11.764 -waveform {0 5.882} [get_pins {amigaclks/pll_hdmi/u_pll/PLLA_inst/CLKOUT1}] -add
create_generated_clock -name sdram_clk -source [get_pins {amigaclks/pll_hdmi/u_pll/PLLA_inst/CLKOUT1}] -master_clock clk85 -multiply_by 1 -phase 180 [get_ports {O_sdram_clk}]
create_clock -name clk_companion -period 50 -waveform {0 25} [get_ports {companion_clk}] -add
create_clock -name clk_hdmi -period 7 -waveform {0 3} [get_pins {amigaclks/pll_hdmi/u_pll/PLLA_inst/CLKOUT0}] -add
create_clock -name clk_osc -period 20 -waveform {0 10} [get_ports {clk}] -add
create_clock -name clk_spi -period 11.764 -waveform {0 5.882} [get_ports {mspi_clk}] -add
create_clock -name clk28 -period 35.292 -waveform {0 17.646} [get_pins {amigaclks/clk_div_5/clkdiv_inst/CLKOUT}]
create_clock -name clk_audio -period 20833 -waveform {0 10416} [get_nets {clk_audio}]

// Estimate CLKOUT2 to the SDRAM clock pin from the Primer GW5A-25 SDF.
set_clock_latency -source -early 2.263 [get_clocks {sdram_clk}]
set_clock_latency -source -late 4.666 [get_clocks {sdram_clk}]

// SDRAM data, address and command setup and hold.
set_output_delay -clock sdram_clk -max 1.5 [get_ports {IO_sdram_dq[*] O_sdram_addr[*] O_sdram_ba[*] O_sdram_dqm[*] O_sdram_cs_n O_sdram_ras_n O_sdram_cas_n O_sdram_wen_n}]
set_output_delay -clock sdram_clk -min -0.8 [get_ports {IO_sdram_dq[*] O_sdram_addr[*] O_sdram_ba[*] O_sdram_dqm[*] O_sdram_cs_n O_sdram_ras_n O_sdram_cas_n O_sdram_wen_n}]

// SYNC_DELAY=3 gives requests three clk85 cycles to STATE_RAS.
// Keep sync, read data and ACK on the default single-cycle paths.
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {sdram/sd_* sdram/sdram_port* sdram/ram_* sdram/refreshcnt*}] 3
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {sdram/sd_* sdram/sdram_port* sdram/ram_* sdram/refreshcnt*}] -hold 2

// set_false_path -from [get_cells {sysctrl/system_cpu*}]
set_false_path -from [get_cells {sysctrl/system_chipset*}]
set_false_path -from [get_cells {sysctrl/system_video*}]
set_false_path -from [get_cells {sysctrl/system_chipmem*}]
set_false_path -from [get_cells {sysctrl/system_slowmem*}]
set_false_path -from [get_cells {sysctrl/system_fastmem*}]
set_false_path -from [get_cells {sysctrl/system_volume*}]

// The disk length register reaches the blitter through the dma priority logic.
// Both live in the chipset, which advances on the 7MHz (and slower) clock
// enables, so these are multi cycle paths on the 28MHz clock.
set_multicycle_path -from [get_regs {*PAULA1/pf1/dsklen*}] -to [get_regs {*AGNUS1/bl1/*}] -setup -end 4
set_multicycle_path -from [get_regs {*PAULA1/pf1/dsklen*}] -to [get_regs {*AGNUS1/bl1/*}] -hold -end 3

// The hdmi audio sample words cross from the 48kHz audio clock into the pixel
// clock domain through a toggle handshake: the data is written a full audio
// period (~10us) before the synchronized toggle releases the capture, so the
// single cycle relationship the analyzer assumes here is meaningless. Left
// unconstrained the path is only met by lucky placement, and when it is not
// the captured sample words pick up wrong bits - audible as noisy samples.
set_false_path -from [get_regs {*packet_picker/audio_sample_word_transfer*}] -to [get_regs {*packet_picker/audio_sample_word_buffer*}]
set_false_path -from [get_cells {sysctrl/system_turbo*}]
set_false_path -from [get_cells {sysctrl/system_cpu*}]
// the TG68K advances at most every second clk28 cycle (CPU_SLOW14 in
// cpu_wrapper.v), so all its internal register to register paths are
// true two cycle paths
set_multicycle_path -from [get_regs {*cpu_inst_p/*}] -to [get_regs {*cpu_inst_p/*}] -setup -end 2
set_multicycle_path -from [get_regs {*cpu_inst_p/*}] -to [get_regs {*cpu_inst_p/*}] -hold -end 1
// get_regs excludes the register file BSRAMs. Reads and writes require
// clkena_lw, so CPU_SLOW14 leaves at least two clk28 cycles between accesses.
// Keep the address and enable pins on their normal timing checks.
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_regs {*cpu_inst_p/*}] -setup -end 2
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_regs {*cpu_inst_p/*}] -hold -end 1
set_multicycle_path -from [get_regs {*cpu_inst_p/*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -setup -end 2
set_multicycle_path -from [get_regs {*cpu_inst_p/*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -hold -end 1
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -setup -end 2
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -hold -end 1
// Agnus supplies PAL/NTSC, the long-field flag, interlace, and native raster timing to HDMI.
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/display_pal*}] -to [get_regs {hdmi/*}]
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/long_frame*}] -to [get_regs {hdmi/*}]
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/lace*}] -to [get_regs {hdmi/*}]
set_false_path -from [get_regs {*minimig/AGNUS1/bc1/native_timing*}] -to [get_regs {hdmi/*}]

// The companion controller supplies the HDMI screen mode.
set_false_path -from [get_regs {sysctrl/system_video_screen*}] -to [get_regs {hdmi/*}]
