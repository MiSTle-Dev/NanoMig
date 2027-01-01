// QSPI_KICKSTART: the flash reader (misc/flash_qspi.v) takes the phase of
// clk28 from clk7_en. Its first sample must see the enable at the next clk85
// edge, not at the third one nanomig_common.sdc allows for clk28 to clk85.
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/sync_d*}] 1
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/sync_d*}] -hold 0

// It answers on the last clk85 edge before a clk28 edge, half a clock earlier.
// The data is used a clk28 clock after that.
set_multicycle_path -from [get_regs {flash/ack* flash/bus_rdy*}] -to [get_clocks {clk28}] -start 1
set_multicycle_path -from [get_regs {flash/ack* flash/bus_rdy*}] -to [get_clocks {clk28}] -hold -start 0

// The request for a single word is taken in half a clock after it changed.
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/bus_req_s*}] 1
set_multicycle_path -from [get_clocks {clk28}] -to [get_regs {flash/bus_req_s*}] -hold 0

// WP and HOLD are data pins as well with quad reads. The limits are those of
// the other two in nanomig_common.sdc.
set_max_delay -from [get_clocks {clk85}] -to [get_ports {mspi_wp mspi_hold}] 9.4
set_min_delay -from [get_regs {flash/*pin_out*}] -to [get_ports {mspi_wp mspi_hold}] 1.5
