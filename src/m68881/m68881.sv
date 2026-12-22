// MC68881 digital pins (MC68881UM, second edition, ch. 9).
// ce and ce_n mark CLK rising and falling edges on clk_sys.
// SIZE low uses A0 as an address. SIZE high uses A0 to select 16 (0) or 32 (1) bits.
// r_w is high on reads. d_oe[3] controls D31-D24 and d_oe[0] controls D7-D0.
// dsack_n_o[1] is DSACK1.
module m68881
	import m68881_pkg::*;
#(
	parameter bit SAVESTATE = 1'b1,
	parameter logic [7:0] VERSION = 8'h1f    // FSAVE version byte: $1F or $3F (p. 6-34)
) (
	input  wire        clk_sys,
	input  wire        ce,
	input  wire        ce_n,
	input  wire        reset_n,

	input  wire [4:0]  a,
	input  wire        size_n,
	input  wire        as_n,
	input  wire        cs_n,
	input  wire        r_w,
	input  wire        ds_n,
	input  wire [31:0] d_i,
	output wire [31:0] d_o,
	output wire [3:0]  d_oe,
	output wire [1:0]  dsack_n_o,
	output wire [1:0]  dsack_n_oe,
	output wire        sense_n,

	input  wire        ss_shift,
	input  wire        ss_si,
	output wire        ss_so,
	output wire        ss_busy,
	// While frozen, the savestate engine moves FP0-FP7 through this port.
	input  wire        ss_ram,
	input  wire [2:0]  ss_ram_addr,
	input  wire        ss_ram_we,
	input  wire [79:0] ss_ram_wdata,
	output wire [79:0] ss_ram_rdata
);

	wire reset = !reset_n;

	wire        ev, ev_write;
	wire [4:0]  ev_addr;
	wire [3:0]  ev_lanes;
	wire [31:0] ev_data;
	wire [15:0] cu_response, cu_save, cu_restore;
	wire [31:0] cu_operand;
	wire [7:0]  cu_regsel;
	wire        cu_hold_op;
	wire        cu_hold = 1'b0;
	wire        biu_so, biu_busy, cu_busy;

	wire        apu_start, apu_abort, apu_reset;
	wire [15:0] apu_cmd, fpcr;
	wire [7:0]  apu_mask;
	wire [31:0] fpsr, in_data;
	wire        in_valid, out_take, exc_op_we;
	wire [1:0]  exc_op_idx;
	wire [31:0] exc_op_wdata;

	wire        apu_busy, apu_unknown, cu_so, in_take, out_valid;
	wire        save_req, restore_req, apu_saving, out_hold;
	wire [31:0] out_data;

	// FMOVEM: the CU holds the list mask and answers the CPU's register-select
	// read itself, so the APU's mask input is fed from it and its mask beat
	// (191) is discarded rather than sent as data.
	wire        fmm = (apu_cmd[15:14] == 2'b11);
	wire        apu_in_valid, apu_in_take, apu_out_valid, apu_out_take, in_aux, out_aux;
	wire [31:0] apu_in_data, apu_out_data;
	wire        aux_in   = fmm && in_aux;
	wire        aux_out  = fmm && out_aux;
	assign apu_in_valid = aux_in ? 1'b1 : in_valid;
	assign apu_in_data  = aux_in ? {24'd0, apu_mask} : in_data;
	assign in_take      = !aux_in && apu_in_take;
	assign out_valid    = apu_out_valid && !aux_out;
	assign out_data     = apu_out_data;
	assign apu_out_take = out_take || aux_out;
	wire        fpsr_we;
	wire [31:0] fpsr_wdata;
	wire [95:0] exc_op;

	m68881_biu #(.SAVESTATE(SAVESTATE)) biu (
		.clk_sys, .ce, .ce_n, .reset,
		.a, .size_n, .as_n, .cs_n, .r_w, .ds_n,
		.d_i, .d_o, .d_oe, .dsack_n_o, .dsack_n_oe,
		.cu_response, .cu_save, .cu_restore, .cu_operand, .cu_regsel,
		.cu_hold, .cu_hold_op,
		.ev, .ev_write, .ev_addr, .ev_lanes, .ev_data,
		.ss_shift, .ss_si, .ss_so(biu_so), .ss_busy(biu_busy)
	);

	m68881_cu #(.SAVESTATE(SAVESTATE), .VERSION(VERSION)) cu (
		.clk_sys, .ce, .reset,
		.ev, .ev_write, .ev_addr(ev_addr[4:1]), .ev_lanes, .ev_data,
		.cu_response, .cu_save, .cu_restore, .cu_operand, .cu_regsel, .cu_hold_op,
		.apu_start, .apu_abort, .apu_reset, .apu_cmd, .apu_mask, .fpcr, .fpsr,
		.apu_busy, .save_req, .restore_req, .apu_saving, .out_hold, .in_valid, .in_data, .in_take, .out_valid, .out_data, .out_take,
		.fpsr_we, .fpsr_wdata, .exc_op, .exc_op_we, .exc_op_idx, .exc_op_wdata,
		.ss_shift, .ss_si(biu_so), .ss_so(cu_so), .ss_busy(cu_busy)
	);

	m68881_apu #(.SAVESTATE(SAVESTATE)) apu (
		.clk_sys, .ce, .reset,
		.start(apu_start), .cancel(apu_abort || apu_reset), .init(apu_reset),
		.save_req, .restore_req, .saving(apu_saving), .out_hold, .cmd(apu_cmd), .fpcr, .fpsr,
		.busy(apu_busy), .in_valid(apu_in_valid), .in_data(apu_in_data), .in_take(apu_in_take),
		.out_valid(apu_out_valid), .out_data(apu_out_data), .out_take(apu_out_take), .in_aux, .out_aux,
		.fpsr_we, .fpsr_wdata, .exc_op, .exc_op_we, .exc_op_idx, .exc_op_wdata,
		.unknown(apu_unknown),
		.ss_shift, .ss_si(cu_so), .ss_so,
		.ss_ram, .ss_ram_addr, .ss_ram_we, .ss_ram_wdata, .ss_ram_rdata
	);
	wire unused = &{1'b0, apu_unknown, ev_addr[0]};

	// Quiet point: no bus cycle open, no CU pulse in flight, the APU idle.
	assign ss_busy = biu_busy || cu_busy || apu_busy || apu_out_valid;

	// MC68881UM p. 9-5, §9.11: SENSE is bonded to ground.
	assign sense_n = 1'b0;

endmodule
