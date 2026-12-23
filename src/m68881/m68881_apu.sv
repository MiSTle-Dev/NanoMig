// MC68881 arithmetic processing unit: microsequencer, dispatch PLAs and the
// execution unit. A command starts at PC 000. Its mode 000 words hand over
// to A1 (preparation), then A2 (execution); the routine ends at a blank word.
//
// Busy frames: a save
// request suspends the routine at the start of the next n121 word, records
// the resume PC, return stack and private latches as six words, and runs the
// save routine 2ce, whose 43 beats leave through the operand port. A restore
// runs 18a on 44 inbound beats, rebuilds those six words and resumes at the
// saved word from its Q slot.
module m68881_apu
	import m68881_pkg::*;
#(
	parameter bit SAVESTATE = 1'b1
) (
	input  wire          clk_sys,
	input  wire          ce,
	input  wire          reset,

	input  wire          start,
	input  wire          cancel,
	input  wire          init,       // rerun register initialization (null FRESTORE)
	input  wire          save_req,   // suspend at the next checkpoint and save
	input  wire          restore_req,// run the busy restore routine and resume
	output wire          saving,     // a busy save is under way
	input  wire          out_hold,   // the consumer holds a longword it cannot pass on
	input  wire [15:0]   cmd,
	input  wire [15:0]   fpcr,
	input  wire [31:0]   fpsr,
	output wire          busy,
	input  wire          in_valid,
	input  wire [31:0]   in_data,
	output wire          in_take,
	output wire          out_valid,
	output wire [31:0]   out_data,
	input  wire          out_take,
	output wire          in_aux,     // the pending read wants an auxiliary input
	output wire          out_aux,    // out_data is the list mask beat
	output wire          fpsr_we,    // FPSR update for the control unit
	output wire [31:0]   fpsr_wdata,
	output wire [95:0]   exc_op,
	input  wire          exc_op_we,
	input  wire [1:0]    exc_op_idx,
	input  wire [31:0]   exc_op_wdata,
	output wire          unknown,    // an unresolved control or stack fault

	input  wire          ss_shift,
	input  wire          ss_si,
	output wire          ss_so,
	input  wire          ss_ram,
	input  wire [2:0]    ss_ram_addr,
	input  wire          ss_ram_we,
	input  wire [79:0]   ss_ram_wdata,
	output wire [79:0]   ss_ram_rdata
);

	typedef enum logic [1:0] {PH_A1, PH_A2, PH_RUN} phase_t;
	typedef enum logic [1:0] {FM_NONE, FM_SAVE, FM_REST} fmode_t;

	phase_t      phase;
	logic        out_ph;     // A3 has dispatched (phase 'out' in the frame)
	logic [15:0] cmd_r;
	logic        fault;      // stop the routine after an unresolved control
	logic        init_req;   // root 189 loads NaN into FP0-FP7 after reset
	logic [14:0] words;      // runaway limit; FMOD/FREM at the widest gap run ~18,000 words
	fmode_t      fm;
	logic        fm_end;     // the frame routine's last word (1af) has retired
	logic [5:0][31:0] img;   // continuation words, [5] = resume PC word
	logic [15:0] low;        // low half of the beat taken at 281

	wire [9:0]   pc;
	wire [24:0]  uword;
	wire [123:0] nword;
	wire         valid, step, seq_busy, done, err, ext_used, k_we, slot_p, tick, eu_unknown;
	wire [7:0]   k, k_wdata;
	wire [11:0]  a2_in;
	wire [1:0]   y_tag;
	wire         wait_req;
	wire [9:0]   a1_q, a2_q, a3_q;
	wire [SEQ_SPW-1:0]        seq_sp;
	wire [SEQ_DEPTH-1:0][9:0] seq_ret;
	wire [15:0]  img_pcw, img_flags, img_status;
	wire [31:0]  ctl010;
	seq_edge_t   branch;
	wire         ss_mid0, ss_mid1;

	// A1 pins: p2-p4 source register XOR 2, p5-p7 opclass XOR 5.
	wire [8:0] a1_in = {1'b0, cmd_r[15:13] ^ 3'd5, cmd_r[12:10] ^ 3'd2, 2'b00};
	// A3 pins: p0-p1 destination tag XOR 2, p2-p4 format XOR 2, p8 high.
	wire [8:0] a3_in = {1'b1, 3'b000, cmd_r[12:10] ^ 3'd2, y_tag ^ 2'd2};
	// 09b hands an outbound operand to A3 (conversion); other mode 000
	// words hand over to A1, then A2.
	wire       to_a3 = (pc == 10'h09b);

	// Dispatch inputs are held from the Q tick so a savestate can rebuild the
	// ROM output; the ROM reads them every clock.
	logic [11:0] a2_r;
	logic [8:0]  a3_r;
	m68881_dispatch dispatch (
		.clk_sys, .rd(1'b1),
		.a1_in, .a2_in(a2_r), .a3_in(a3_r),
		.a1_q, .a2_q, .a3_q
	);

	wire frame   = (fm != FM_NONE);
	wire init_go = init_req && !seq_busy && !start && !cancel && !init && !frame;

	// A save takes the running routine at the start of a checkpoint word.
	// An output longword still pending there is kept only when the consumer
	// is itself holding one (an interrupted transfer); it rides in the low
	// halves of continuation words 0-2.
	wire out_pend = out_valid && !out_take;
	wire at_check = save_req && !frame && seq_busy && valid && !slot_p
		&& nword[123 - 121] && (!out_pend || out_hold) && !start && !cancel;

	// The restored stack: right-aligned non-zero returns in img[0..4].
	logic [SEQ_SPW-1:0]        rs_sp;
	logic [SEQ_DEPTH-1:0][9:0] rs_ret;
	always_comb begin
		/* verilator lint_off UNUSEDSIGNAL */
		logic [31:0] e;
		/* verilator lint_on UNUSEDSIGNAL */
		rs_sp  = '0;
		rs_ret = '0;
		for (int i = 0; i < 5; i++) begin
			e = img[i];
			if (e[25:16] != 10'd0) begin
				rs_ret[rs_sp[2:0]] = e[25:16];
				rs_sp = rs_sp + 1'b1;
			end
		end
	end
	wire resume = fm == FM_REST && fm_end && !seq_busy;

	m68881_seq #(
		.SAVESTATE(SAVESTATE), .PARITY_PAIRING(1'b1), .M110_CALL(1'b1),
		.M010_SPLIT(1'b1), .K_LOCAL(1'b0), .EXT_DISPATCH(1'b1), .K_LOOP(1'b0)
	) seq (
		.clk_sys, .ce, .reset,
		.go(start || init_go || at_check || restore_req), .fresh(start),
		.entry(init_go ? 10'h189 : at_check ? 10'h2ce : restore_req ? 10'h18a :
		       resume ? img[5][25:16] : 10'h000),
		.resume, .resume_sp(rs_sp), .resume_ret(rs_ret), .sp(seq_sp), .ret(seq_ret),
		.halt(cancel || fault || (fm == FM_REST && fm_end && seq_busy)), .stall(wait_req || at_check), .branch,
		.ext_take(to_a3 || phase != PH_RUN), .ext_pc(to_a3 ? a3_q : phase == PH_A1 ? a1_q : a2_q), .ext_used,
		.k_we, .k_wdata, .k, .slot_p, .tick,
		.pc, .uword, .nword, .valid, .step, .busy(seq_busy), .done, .err,
		.ss_shift, .ss_si, .ss_so(ss_mid0)
	);

	m68881_eu #(.SAVESTATE(SAVESTATE)) eu (
		.clk_sys, .reset,
		.begin_op(start || at_check || restore_req), .fresh(start), .flush(cancel), .tick, .slot_p, .pc, .uword, .nword,
		.cmd(cmd_r), .fpcr, .fpsr, .a2_phase(phase == PH_A2 && !to_a3),
		.frame_mode(frame), .frame_begin(at_check), .img_top(img[5]),
		.ctx_load(resume), .ctx_out({img[2][0], img[0][15:0], img[1][15:0]}), .ctx_pcw(img[5][15:0]), .ctx_flags(img[4][15:0]), .ctx_status(img[3][15:0]),
		.img_pcw, .img_flags, .img_status, .ctl010,
		.in_valid, .in_data, .in_take, .out_valid, .out_data, .out_take, .wait_req, .in_aux, .out_aux,
		.fpsr_we, .fpsr_wdata, .exc_op, .exc_op_we, .exc_op_idx, .exc_op_wdata,
		.k, .k_we, .k_wdata,
		.branch, .a2_in, .y_tag, .unknown(eu_unknown),
		.ss_shift, .ss_si(ss_mid0), .ss_so(ss_mid1),
		.ss_ram, .ss_ram_addr, .ss_ram_we, .ss_ram_wdata, .ss_ram_rdata
	);

	// Phase code in the resume word: 0 idle, 1 prepared, 2 executing, 3 converting.
	wire [1:0] ph_code = (phase == PH_A1) ? 2'd0 : (phase == PH_A2) ? 2'd1 : out_ph ? 2'd3 : 2'd2;

	// Captured continuation: five right-aligned returns, then the resume PC
	// with the latches; status and flags ride in the low halves of [3] and [4].
	logic [5:0][31:0] img_cap;
	always_comb begin
		logic [31:0] e;
		for (int i = 0; i < 5; i++) begin
			e = '0;
			if (i >= 5 - int'(seq_sp))
				e[25:16] = seq_ret[i - (5 - int'(seq_sp))];
			img_cap[i] = e;
		end
		if (out_pend) begin
			img_cap[0][15:0] = out_data[31:16];
			img_cap[1][15:0] = out_data[15:0];
			img_cap[2][0]    = 1'b1;
		end
		img_cap[3][15:0] = img_status;
		img_cap[4][15:0] = img_flags;
		img_cap[5] = {6'd0, pc, img_pcw[15:8], ph_code, img_pcw[5:0]};
	end


	always_ff @(posedge clk_sys) begin
		if (reset) begin
			phase <= PH_A1;
			out_ph <= 1'b0;
			cmd_r <= '0;
			fault <= 1'b0;
			words <= '0;
			init_req <= 1'b1;
			fm <= FM_NONE;
			fm_end <= 1'b0;
			img <= '0;
			low <= '0;
			a2_r <= '0;
			a3_r <= '0;
		end else if (!(SAVESTATE && ss_shift)) begin
			if (init)
				init_req <= 1'b1;
			else if (init_go)
				init_req <= 1'b0;
			fault <= unknown || (words == 15'h7fff);
			if (tick && !slot_p) begin
				a2_r <= a2_in;
				a3_r <= a3_in;
			end
			if (start || init_go || at_check || restore_req || resume)
				words <= '0;
			else if (step && words != 15'h7fff)
				words <= words + 15'd1;

			if (start) begin
				phase  <= PH_A1;
				out_ph <= 1'b0;
				cmd_r  <= cmd;
			end else if (init_go) begin
				phase <= PH_RUN;
			end else if (ext_used && !frame) begin
				phase <= phase_t'((phase == PH_A1) ? PH_A2 : PH_RUN);
				if (to_a3)
					out_ph <= 1'b1;
			end

			// Busy frame engine.
			if (cancel && !restore_req) begin
				fm <= FM_NONE;
				fm_end <= 1'b0;
			end else if (at_check) begin
				img <= img_cap;
				fm <= FM_SAVE;
				fm_end <= 1'b0;
			end else if (restore_req) begin
				img <= '0;
				low <= '0;
				fm <= FM_REST;
				fm_end <= 1'b0;
			end else if (frame) begin
				if (fm == FM_REST && pc == 10'h281 && tick && slot_p)
					low <= in_data[15:0];
				// Handoff words shift the continuation: saves toward the top,
				// restores from the top, appending control 010 with the 281 half.
				if (tick && slot_p && uword[13:11] == 3'b100) begin
					if (uword[14])
						img <= {img[4:0], 32'd0};
					else
						img <= {{ctl010[31:16], low}, img[5:1]};
				end
				// The restore routine ends at 1af; the save routine at a blank word.
				if (fm == FM_REST && tick && slot_p && pc == 10'h1af)
					fm_end <= 1'b1;
				if ((fm_end || fm == FM_SAVE) && !seq_busy) begin
					if (fm == FM_REST) begin
						cmd_r  <= ctl010[31:16];
						phase  <= phase_t'((img[5][7:6] == 2'd0) ? PH_A1 : (img[5][7:6] == 2'd1) ? PH_A2 : PH_RUN);
						out_ph <= img[5][7:6] == 2'd3;
					end
					fm <= FM_NONE;
					fm_end <= 1'b0;
				end
			end
		end
	end

	assign saving  = fm == FM_SAVE || at_check;
	assign busy    = seq_busy || start || init_req || frame || restore_req;
	assign unknown = eu_unknown || err || (at_check && seq_sp > SEQ_SPW'(5));
	wire unused = &{1'b0, done, img_pcw[7:6], ctl010[15:0]};
	assign ss_so = ss_mid1;

endmodule
