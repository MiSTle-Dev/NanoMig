// QSPI_KICKSTART without a cpu cache: the flash reader (misc/flash_qspi.v,
// WORD_READS) takes the phase of clk28 from clk7_en. Its first sample must see
// the enable at the next clk85 edge, not at the third one nanomig_common.sdc
// allows for clk28 to clk85.
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/sync_d*}] 1
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/sync_d*}] -hold 0

// The command starts 1.5 clk85 clocks after the 68000 set its address
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/busy* flash/bus_idle* flash/mspi_cs_i* flash/t_*}] 2
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/busy* flash/bus_idle* flash/mspi_cs_i* flash/t_*}] -hold 1

// WP and HOLD are data pins as well with quad reads. The limits are those of
// the other two in nanomig_common.sdc.
set_max_delay -from [get_clocks {clk85}] -to [get_ports {mspi_wp mspi_hold}] 9.4
set_min_delay -from [get_regs {flash/*pin_out*}] -to [get_ports {mspi_wp mspi_hold}] 1.5
