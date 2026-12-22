// get_regs excludes the register file BSRAMs. Reads and writes require
// clkena_lw, so CPU_SLOW14 leaves at least two clk28 cycles between accesses.
// Keep the address and enable pins on their normal timing checks.
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_regs {*cpu_inst_p/*}] -setup -end 2
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_regs {*cpu_inst_p/*}] -hold -end 1
set_multicycle_path -from [get_regs {*cpu_inst_p/*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -setup -end 2
set_multicycle_path -from [get_regs {*cpu_inst_p/*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -hold -end 1
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -setup -end 2
set_multicycle_path -from [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DO*}] -to [get_pins {*cpu_inst_p/regfile_block_ram.regfile_*/DI*}] -hold -end 1
