// MC68881 microsequencer. The uPC addresses the microcode
// and nanocode stores together. Each word runs for two CLKs and then picks
// the next address from its narrow word:
//
//   A9  = {u0..u8, u9}    A14 = {u0..u8, u14}    (lane j is bit 24-j)
//   B15 = {u16..u24, u15} B10 = {u16..u24, u10}  mode = u11..u13
//
//   010 call A9 if u10 else A14, saving B15     001 return, or A14 if u10
//   101 return or A14                           011 110 111 one of four edges
//   000 100 hand control back
//
// The condition logic supplies the edge for the current word. A mode 111
// word that loops to itself with n83 counts K to 64 instead. A blank word
// ends the routine without using a cycle.
module m68881_seq
	import m68881_pkg::*;
#(
	parameter bit SAVESTATE      = 1'b1,
	parameter bit PARITY_PAIRING = 1'b0,
	// Mode 110 calls when it takes the A edge a 010 call would take, else
	// jumps.
	parameter bit M110_CALL      = 1'b0,
	// Mode 010 takes the other A edge as a plain jump when the branch input
	// selects it.
	parameter bit M010_SPLIT     = 1'b0,
	// The execution unit owns K loads; the literal preload here is off.
	parameter bit K_LOCAL        = 1'b1,
	// Modes 000/100 jump to A14 on that edge, or take ext_pc when ext_take.
	parameter bit EXT_DISPATCH   = 1'b0,
	// Count mode 111 n83 self-loops to K = 64 here; off when the execution
	// unit decides loop exits from its own terminal count.
	parameter bit K_LOOP         = 1'b1
) (
	input  wire          clk_sys,
	input  wire          ce,       // CLK rising edge
	input  wire          reset,

	input  wire          go,       // start at entry
	input  wire          fresh,    // a new command: K clears (a busy frame shows it)
	input  wire [9:0]    entry,
	// Resume a restored routine: pc and return stack (deepest first).
	input  wire          resume,
	input  wire [SEQ_SPW-1:0]        resume_sp,
	input  wire [SEQ_DEPTH-1:0][9:0] resume_ret,
	output wire [SEQ_SPW-1:0]        sp,
	output wire [SEQ_DEPTH-1:0][9:0] ret,
	input  wire          halt,     // abort
	input  wire          stall,    // hold the running word (operand wait)
	input  seq_edge_t    branch,     // condition outcome for the retiring word
	input  wire          ext_take,   // modes 000/100: continue at ext_pc
	input  wire [9:0]    ext_pc,
	output wire          ext_used,   // ext_pc was taken this clock
	input  wire          k_we,
	input  wire [7:0]    k_wdata,
	output wire [7:0]    k,
	output wire          slot_p,     // the running CLK is the word's second
	output wire          tick,       // a CLK of the running word ends this clock

	output wire [9:0]    pc,
	output logic [24:0]  uword,
	output logic [123:0] nword,
	output wire          valid,    // uword and nword belong to pc
	output wire          step,     // the word at pc retired
	output wire          busy,
	output wire          done,
	output wire          err,

	input  wire          ss_shift,
	input  wire          ss_si,
	output wire          ss_so
);

	seq_state_t st;

	// The ROMs read the address pc takes at this edge, and their outputs are
	// registered, so the words reach the datapath from flip-flops a clock later,
	// exactly when they did when the ROMs read pc itself.
	logic [9:0]   pc_next;
	logic [24:0]  uword_rom;
	logic [123:0] nword_rom;
	m68881_urom urom (.clk_sys, .rd(1'b1), .addr(pc_next), .q(uword_rom));
	m68881_nrom #(.PARITY_PAIRING(PARITY_PAIRING)) nrom (.clk_sys, .rd(1'b1), .addr(pc_next), .q(nword_rom));
	always_ff @(posedge clk_sys) begin
		uword <= uword_rom;
		nword <= nword_rom;
	end

	function automatic logic ln(input logic [123:0] w, input int j);
		ln = w[123 - j];
	endfunction

	wire [8:0] a_base = uword[24:16];
	wire [8:0] b_base = uword[8:0];
	wire [9:0] a9     = {a_base, uword[15]};
	wire [9:0] a14    = {a_base, uword[10]};
	wire [9:0] b15    = {b_base, uword[9]};
	wire [9:0] b10    = {b_base, uword[14]};
	wire       u10    = uword[14];
	wire [2:0] mode   = uword[13:11];
	wire       blank  = (uword == 25'd0);

	// Counter loop and its preload.
	wire       loop   = K_LOOP && (mode == 3'b111) && ln(nword, 83) && (a9 == st.pc);
	wire       kload  = K_LOCAL && ((ln(nword, 57) && ln(nword, 65)) || (ln(nword, 58) && ln(nword, 66)));
	wire [5:0] low6   = {ln(nword, 50), ln(nword, 49), ln(nword, 48), ln(nword, 47), ln(nword, 46), ln(nword, 45)};

	logic [9:0] edge_pc;
	always_comb begin
		case (branch)
			EDGE_A9:  edge_pc = a9;
			EDGE_A14: edge_pc = a14;
			EDGE_B15: edge_pc = b15;
			default:  edge_pc = b10;
		endcase
	end

	// Next address, return and call actions of the retiring word.
	logic [9:0] next;
	logic       push, pop, stop, ext;
	always_comb begin
		next = edge_pc;
		push = 1'b0;
		pop  = 1'b0;
		stop = 1'b0;
		ext  = 1'b0;
		case (mode)
			3'b010: begin
				if (M010_SPLIT && branch == (u10 ? EDGE_A14 : EDGE_A9)) begin
					next = u10 ? a14 : a9;
				end else begin
					next = u10 ? a9 : a14;
					push = 1'b1;
				end
			end
			3'b001, 3'b101: begin
				if ((mode == 3'b101 || u10) && branch == EDGE_A14)
					next = a14;
				else
					pop = 1'b1;
			end
			3'b110: begin
				if (M110_CALL && next == (u10 ? a9 : a14))
					push = 1'b1;
			end
			3'b111: begin
				if (loop)
					next = (st.k == 8'd64) ? b15 : a9;
			end
			3'b000, 3'b100: begin
				if (EXT_DISPATCH && branch == EDGE_A14)
					next = a14;
				else if (EXT_DISPATCH && ext_take) begin
					next = ext_pc;
					ext  = 1'b1;
				end else
					stop = 1'b1;
			end
			default: begin
			end
		endcase
	end

	// Return addresses, deepest first; sp counts live entries.
	localparam int IW = $clog2(SEQ_DEPTH);
	logic [SEQ_DEPTH-1:0][9:0] saved, pushed;
	assign saved = st.ret;
	always_comb begin
		pushed = saved;
		pushed[st.sp[IW-1:0]] = b15;
	end
	wire [9:0] top = saved[st.sp[IW-1:0] - IW'(1)];

	// After a savestate load the ROM outputs are stale; fetch again first.
	logic shifted;
	always_ff @(posedge clk_sys)
		shifted <= SAVESTATE && ss_shift;

	wire retire = st.run && st.fetched && !blank && ce && !stall && !shifted && st.half;
	always_comb begin
		pc_next = st.pc;
		if (reset)
			pc_next = '0;
		else if (!(SAVESTATE && ss_shift) && !halt) begin
			if (go || resume)
				pc_next = entry;
			else if (retire)
				pc_next = (pop && !stop && st.sp != '0) ? top : next;
		end
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			st <= '0;
		end else if (!(SAVESTATE && ss_shift)) begin
			st.done    <= 1'b0;
			st.step    <= 1'b0;
			st.fetched <= !shifted;
			st.pc      <= pc_next;
			if (halt) begin
				st.run <= 1'b0;
				st.sp  <= '0;
			end else if (go || resume) begin
				st.run     <= 1'b1;
				st.half    <= 1'b0;
				st.fetched <= 1'b0;
				st.sp      <= resume ? resume_sp : '0;
				if (fresh)
					st.k <= '0;
				if (resume)
					st.ret <= resume_ret;
			end else if (st.run && st.fetched && blank && !shifted) begin
				st.run  <= 1'b0;
				st.done <= 1'b1;
			end else if (st.run && st.fetched && ce && !stall && !shifted) begin
				st.half <= !st.half;
				if (st.half) begin
					st.step    <= 1'b1;
					st.half    <= 1'b0;
					st.fetched <= 1'b0;
					if (kload)
						st.k <= {2'b00, low6};
					else if (loop && st.k != 8'd64)
						st.k <= st.k + 8'd1;
					if (push) begin
						if (st.sp == SEQ_SPW'(SEQ_DEPTH))
							st.err <= 1'b1;
						else begin
							st.ret <= pushed;
							st.sp    <= st.sp + 1'b1;
						end
					end
					if (stop || (pop && st.sp == '0)) begin
						st.run  <= 1'b0;
						st.done <= 1'b1;
					end else if (pop) begin
						st.sp <= st.sp - 1'b1;
					end
				end
				if (k_we)
					st.k <= k_wdata;
			end
		end
	end

	assign tick     = st.run && st.fetched && ce && !blank && !halt && !go && !resume && !stall && !shifted;
	assign sp       = st.sp;
	assign ret      = st.ret;
	assign slot_p   = st.half;
	assign ext_used = tick && st.half && ext && !stop;
	assign k        = st.k;
	assign pc    = st.pc;
	assign valid = st.fetched;
	assign step  = st.step;
	assign busy  = st.run;
	assign done  = st.done;
	assign err   = st.err;
	assign ss_so = ss_si;

endmodule
