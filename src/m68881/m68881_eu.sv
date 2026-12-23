// MC68881 execution unit datapath. Each microword runs two slots, Q then P;
// nanocode lane j+1 controls Q and lane j controls P where a lane pair exists.
//
//   regs --P read--> ABUS <-A-B-> BBUS <-- AU latch, ATEMP, SR2B, SL1B,
//    ^                 |  \A-I       |       F/J/K, NORTH, barrel
//    +--Q write--------+   AIN --> [~] --+--> AU --> latch
//                          BBUS/ATEMP -> shift --+
//
// Branch inputs are taken from the state at the start of each word and
// registered at the end of Q. The FPSR is staged and posted at the
// completion word (n118).
module m68881_eu
	import m68881_pkg::*;
#(
	parameter bit SAVESTATE = 1'b1
) (
	input  wire          clk_sys,
	input  wire          reset,

	input  wire          begin_op,   // a new instruction starts (FPSR staging clears)
	input  wire          fresh,      // a new command: scratch registers clear
	input  wire          flush,      // the instruction was cancelled
	input  wire          tick,       // the current slot ends this clock
	input  wire          slot_p,     // 0 Q, 1 P
	input  wire [9:0]    pc,
	input  wire [24:0]   uword,
	input  wire [123:0]  nword,
	input  wire [15:0]   cmd,
	input  wire [15:0]   fpcr,
	input  wire [31:0]   fpsr,
	input  wire          a2_phase,   // mode 000 is the A2 handoff

	// Busy frame transfers. In frame
	// mode handoffs take A14 and the FPSR is left alone; frame_begin presets
	// control 001 with the command; img_top joins the 2fa/2db output beats;
	// ctx_load reloads the private latches from a restored frame.
	input  wire          frame_mode,
	input  wire          frame_begin,
	input  wire [31:0]   img_top,
	input  wire          ctx_load,
	input  wire [32:0]   ctx_out,    // a pending output longword, with its valid bit
	input  wire [15:0]   ctx_pcw,
	input  wire [15:0]   ctx_flags,
	input  wire [15:0]   ctx_status,
	output wire [15:0]   img_pcw,    // phase bits 7:6 are the APU's
	output wire [15:0]   img_flags,
	output wire [15:0]   img_status,
	output wire [31:0]   ctl010,

	// Operand port: longwords from and to the control unit.
	input  wire          in_valid,
	input  wire [31:0]   in_data,
	output logic         in_take,
	output wire          out_valid,
	output wire [31:0]   out_data,
	input  wire          out_take,
	output logic         wait_req,   // hold the slot: operand not ready or output full
	output wire          in_aux,     // this read is an auxiliary input (n119:n120 = 01)
	output wire          out_aux,    // the buffered output is the list mask beat (191)

	output wire          fpsr_we,
	output wire [31:0]   fpsr_wdata,

	// Idle-frame exceptional operand: T3 as +08 (sign, 15-bit exponent), +0c
	// (mantissa 65:34) and +10 (33:2).
	output wire [95:0]   exc_op,
	input  wire          exc_op_we,
	input  wire [1:0]    exc_op_idx,   // 2 = +08, 1 = +0c, 0 = +10
	input  wire [31:0]   exc_op_wdata,

	input  wire [7:0]    k,          // KCNTR, held by the sequencer
	output logic         k_we,
	output logic [7:0]   k_wdata,

	output seq_edge_t    branch,     // for the word now running
	output logic [11:0]  a2_in,      // A2 inputs; sample at the end of Q
	output wire  [1:0]   y_tag,      // destination tag for A3
	output logic         unknown,    // this word used an unresolved control

	input  wire          ss_shift,
	input  wire          ss_si,
	output wire          ss_so,
	// While the savestate engine holds ss_ram, it reads and writes FP0-FP7.
	input  wire          ss_ram,
	input  wire [2:0]    ss_ram_addr,
	input  wire          ss_ram_we,
	input  wire [79:0]   ss_ram_wdata,
	output wire [79:0]   ss_ram_rdata
);

	localparam logic [66:0] MASK = {67{1'b1}};

	// Architectural registers: sign, biased exponent, mantissa.
	// FP0-FP7 in an MLAB, register i at address i.
	(* ramstyle = "MLAB, no_rw_check" *) logic [79:0] fpr [0:7];
	// Working registers T0-T3: sign, exponent half, mantissa half.
	logic [3:0]        t_sign;
	logic [3:0][66:0]  t_exp, t_mant;
	logic [66:0]       L, R, ATEMP, SL, SR, au;
	logic [16:0]       F;
	logic [7:0]        J, aconst, mode_byte;
	logic [6:0]        count, selector;
	logic [2:0]        win;              // Booth window taken from SR2B
	logic              scan;             // the previous slot took a window
	logic              armed;            // the leading-zero count drives an idle CBUS
	logic              signfill;
	logic              C, V, N, sticky, no_norm, S, D;
	logic              entry_v, terminal, round_ix;
	logic [1:0]        fmt, X, Y;
	logic [2:0]        prev_p;           // C, V, N of the previous word's P
	logic [2:0]        q_flags;          // C, V, N of this word's Q
	logic [4:0][31:0]  ctl;              // internal control fields 001 010 011 110 111
	logic              out_full, out_mask;
	logic [31:0]       out_word;
	seq_edge_t         branch_r;
	// FPSR staging.
	logic              inex1, pending, q_valid, cc_valid, fpsr_post;
	logic [4:0]        exc_mask;         // exception byte bits 6:2
	logic [7:0]        quotient;
	logic [3:0]        fpcc;
	logic [31:0]       fpsr_r;

	// Saved at a quiet point: T3, the idle frame's operand, through the chain;
	// the registers through their RAM port.
	wire               ram_ss  = SAVESTATE && ss_ram;
	wire [SS_T3-1:0]   ss_bits = {t_sign[3], t_exp[3], t_mant[3]};

	// ln[j] is lane j; ls[j] is lane j+1 in Q and lane j in P.
	logic [123:0] ln, ls;
	always_comb
		for (int j = 0; j < 124; j++)
			ln[j] = nword[123 - j];
	wire          q  = !slot_p;
	assign ls = q ? {1'b0, ln[123:1]} : ln;
	wire [7:0]   lit = {ln[56], ln[51], ln[50], ln[49], ln[48], ln[47], ln[46], ln[45]};
	wire [2:0]   mode = uword[13:11];
	wire         u10  = uword[14];
	wire [3:0]   ctx  = {ln[67], ln[68], ln[73], ln[74]};

	// Register port.
	wire [2:0] bank = {ln[110], ln[113], ln[116]};
	wire [1:0] sub  = {ln[114], ln[115]};
	wire       pwr  = ln[111];
	wire       pexp = ln[112];
	// A store (opclass 011) names its source register in bits 9:7.
	wire [2:0] src_reg = (cmd[15:13] == 3'b011) ? cmd[9:7] : cmd[12:10];
	wire [2:0] dst_reg = cmd[9:7];
	// Lists address the register in the count's low bits; predecrement reverses them.
	wire [2:0] held    = count[2:0] ^ ((cmd[15:12] == 4'b1110) ? 3'd7 : 3'd0);
	// Counts 12-15 on bank 110 address T0-T3 (frame transfers).
	wire       t_held  = (bank == 3'b110) && (count[3:2] == 2'b11);
	wire [1:0] t_idx   = count[1:0];
	// Enabled SNAN, OPERR and DZ keep the destination register (UM pp. 6-7 to 6-14).
	wire       fp_hold = (cmd[15:13] == 3'b000 || cmd[15:13] == 3'b010)
		&& (({1'b0, exc_mask, 2'b00} & fpcr[15:8] & 8'h64) != 8'd0);
	wire [2:0] fp_idx  = (bank == 3'b110) ? held : (bank == 3'b111) ? src_reg : dst_reg;
	// Inbound operand: bit 31 is the sign; on an exponent word bit 30 is
	// inverted and sign-extended to make the 17-bit internal exponent.
	wire [30:0] in_e   = (in_data[30:0] ^ 31'h40000000);
	wire [66:0] in_val = pexp ? {in_e[30], in_e[30], in_e, 34'd0} : {1'b0, in_data, 34'd0};
	wire        op_in  = !q && !pwr && bank == 3'b011;
	wire        op_out = q && pwr && bank == 3'b011;
	wire [79:0] fp_cur = fpr[ram_ss ? ss_ram_addr : fp_idx];
	wire [79:0] fp_new;

	// Signed F = E - 1 against the extended range (MC68881UM 6.1.5).
	wire        f_under   = $signed(F) < -17'sd16384;
	wire        f_inrange = !f_under && ($signed(F) < 17'sd16383);

	// Leading zeros of SR2B[65:50] for the armed count.
	logic [4:0] lz16;
	always_comb begin
		lz16 = 5'd16;
		for (int b = 50; b < 66; b++)
			if (SR[b])
				lz16 = 5'(65 - b);
	end

	// CBUS for this slot.
	logic [7:0] cb;
	always_comb begin
		logic done;
		done = 1'b0;
		cb = 8'd0;
		if (ls[57]) begin
			done = 1'b1;
			if (!ln[56])
				cb = lit;
			else if (ln[57] == ln[58])
				cb = {1'b0, lit[6:2], fmt};
			else if ({ls[59], ls[61]} == 2'b00)
				cb = {1'b0, lit[6:0]};
			else
				done = 1'b0;
		end
		if (!done) begin
			case ({ls[59], ls[61]})
				2'b11: cb = F[7:0];
				2'b10: cb = J;
				2'b01: cb = k;
				default: begin
					if (q && ln[97])
						cb = {1'b0, count};
					else if (armed) begin
						if (SR[65:50] != 16'd0)
							cb = ln[54] ? 8'd0 : {3'd0, lz16};
						else if (SR[49:34] != 16'd0)
							cb = 8'd16;
						else
							cb = (SR[33:18] != 16'd0) ? 8'd32 : 8'd48;
					end
				end
			endcase
		end
	end

	// A Q CBUS literal bound for K reaches this slot's B read.
	wire        k_fwd = q && ln[64] && ln[66] && ln[58] && !ln[70];
	wire [7:0]  k_eff = k_fwd ? cb : k;

	// NORTH: constants (page 0) or the atan, log and gain coefficient pages.
	wire [1:0]  north_page = !ln[2] ? 2'd0 : (fmt == 2'd2) ? 2'd2 : ln[1] ? 2'd3 : 2'd1;
	wire [66:0] north_raw;
	wire [15:0] north_exp;
	m68881_north north (.sel(selector), .page(north_page), .raw(north_raw), .exp(north_exp));
	wire [66:0] north_val = (!ln[2] && ln[1]) ? {north_exp[15], north_exp, 50'd0} : north_raw;

	// Port read (P only).
	logic        rd_en, rd_info, rd_sign, port_bad;
	logic [66:0] rd_val;
	always_comb begin
		logic [79:0] r;
		logic [14:0] e;
		logic [31:0] cv;
		rd_en   = 1'b0;
		rd_info = 1'b0;
		rd_sign = 1'b0;
		rd_val  = '0;
		port_bad = 1'b0;
		r  = fp_cur;
		e  = {!r[78], r[77:64]};
		cv = '0;
		if (q && pwr && bank == 3'b100)
			port_bad = 1'b1;
		if (!q && !pwr && bank != 3'b000) begin
			rd_en = 1'b1;
			case (bank)
				3'b111, 3'b101, 3'b110: begin
					if (t_held) begin
						rd_val  = pexp ? t_exp[t_idx] : t_mant[t_idx];
						rd_info = pexp;
						rd_sign = t_sign[t_idx];
					end else if (pexp) begin
						rd_val  = {e[14], e[14], e, 50'd0};
						rd_info = 1'b1;
						rd_sign = r[79];
					end else
						rd_val = {1'b0, r[63:0], 2'b00};
				end
				3'b010: begin
					if (pexp) begin
						rd_val  = t_exp[sub];
						rd_info = 1'b1;
						rd_sign = t_sign[sub];
					end else
						rd_val = t_mant[sub];
				end
				3'b001: begin
					case ({pexp, sub})
						3'b000: cv = {16'd0, fpcr};
						3'b100: cv = fpsr_r;
						3'b101: cv = 32'd0;
						3'b001: cv = ctl[0];
						3'b011: cv = ctl[2];
						3'b110: cv = ctl[3];
						default: cv = ctl[4];
					endcase
					// Control 010 reads the command word at bit 50.
					rd_val = ({pexp, sub} == 3'b010) ? {1'b0, cmd, 50'd0} : {1'b0, cv, 34'd0};
				end
				3'b011: begin
					rd_val  = in_val;
					rd_info = 1'b1;
					rd_sign = in_data[31];
				end
				// Bank 100 (12b, 350) carries no data.
				3'b100: rd_en = 1'b0;
				default: port_bad = 1'b1;
			endcase
		end
	end

	// Previous slot's carry: the prior word's P in Q, this word's Q in P.
	wire         prev_c = q ? prev_p[2] : q_flags[2];
	// Root step: the previous slot's carry enters SL at bit 2; with n33 the
	// slot only forms the next radicand pair and trial.
	wire         root      = ln[39];
	wire         root_full = root && ls[33];
	wire [66:0]  sl_eff    = root ? ({SL[65:0], 1'b0} | {64'd0, prev_c, 2'b00}) : SL;
	wire [66:0]  root_t    = ((prev_c ? au : ATEMP) << 2) | {65'd0, SR[66:65]};
	wire         booth     = ls[91] && ls[86] && ls[12] && ls[14] && scan;
	wire         booth_sticky = booth && (au[1:0] != 2'b00);
	wire [2:0]   sl_code   = {ls[31], ls[33], ls[35]};
	wire         aphase    = (ln[53] != q);

	// Buses, switches and the adder for this slot.
	logic [66:0] a, b, ain, au_a, au_b, bar_l, bar_r;
	logic        round_up, inex, rnd_c;   // rnd_c: carry out of the rounded operand
	logic [67:0] total, bmul;
	logic [7:0]  aconst_now;
	logic        cin;
	always_comb begin
		logic g, rr, lsb, sgn, digit, inv, bias;
		aconst_now = (ln[54] && aphase) ? cb : aconst;
		// In P, n90 with n21 shifts the R just loaded instead of L.
		bar_l = ((!q && ln[90] && ln[21]) ? R : L) << count;
		bar_r = (signfill && R[66]) ? 67'($signed(R) >>> count) : (R >> count);

		a = '0;
		b = '0;
		ain = '0;
		if (ls[106]) begin
			if (ls[93]) b = bar_l;
			else if (ls[108]) a = L;
		end
		if (ls[91]) begin
			if (ls[108]) a = bar_r;
			else if (ls[93]) b = R;
		end
		if (rd_en && !port_bad)
			a = a | rd_val;
		if (!q && ln[0]) b |= north_val;
		if (ls[6]) b |= au;
		if (ls[16] && !ls[23]) b |= ATEMP;
		if (ls[40]) b |= SR;
		if (sl_code == 3'b110) b |= sl_eff;
		if (sl_code == 3'b010 || sl_code == 3'b011) ain = sl_eff;
		if (!ls[77]) begin
			if (ls[71]) b |= {F, 50'd0};
			if (ls[75]) b |= {17'd0, J, 42'd0};
			if (ls[63]) b |= {25'd0, k_eff, 34'd0};
		end
		if (ln[55] && aphase) ain |= {9'd0, aconst_now, 50'd0};

		// A closed switch joins the fields on both sides.
		if (ls[84]) begin
			a = a | b;
			b = a;
		end
		if (ls[86]) begin
			a = a | ain;
			ain = a;
		end

		au_a = ls[10] ? '0 : ain;
		if (ls[8])
			au_a = au_a ^ MASK;
		case ({ls[19], ls[21]})
			2'b00: au_b = '0;
			2'b01: au_b = b;
			2'b10: au_b = ATEMP;
			default: au_b = prev_c ? b : ATEMP;
		endcase
		case ({ls[12], ls[14]})
			2'b10: au_b = au_b << 1;
			2'b01: au_b = au_b << 2;
			2'b11: au_b = 67'($signed(au_b) >>> 2);
			default: ;
		endcase
		cin = q ? ln[5] : ln[3];
		if (ln[4] && cin)
			cin = q ? sticky : !sticky;
		round_up = 1'b0;
		inex = 1'b0;
		rnd_c = 1'b0;
		if (q && ln[18]) begin
			g   = au_b[1];
			rr  = au_b[0];
			lsb = au_b[2];
			sgn = S ^ D;
			inex = g | rr | sticky;
			case (mode_byte[5:4])
				2'd0: round_up = g & (rr | sticky | lsb);
				2'd1: round_up = 1'b0;
				2'd2: round_up = inex & sgn;
				default: round_up = inex & !sgn;
			endcase
			{rnd_c, au_b} = {1'b0, au_b[66:2], 2'b00} + {65'd0, round_up, 2'b00};
		end
		// Approximation step (n2): a held digit chooses add or subtract.
		if (ln[2]) begin
			// In Q, V is still the entry value.
			digit = (q || ln[26]) ? V : entry_v;
			if (ln[29] && ln[30])
				digit = !sl_eff[66];
			if (ls[10] && digit) begin
				au_a = '0;
				cin  = 1'b0;
			end else begin
				inv  = ls[8];
				bias = ln[0] ? (cin & !inv) : inv;
				au_a = ain ^ ((inv ^ digit) ? MASK : '0);
				cin  = bias ^ digit;
			end
		end
		total = {1'b0, au_a} + {rnd_c, au_b} + {67'd0, cin};
		// Booth radix-4 multiply step on the previous window.
		bmul = '0;
		if (booth) begin
			case (win)
				3'd1, 3'd2: bmul = {2'b00, R[66:1]};
				3'd3:       bmul = {1'b0, R[66:1], 1'b0};
				3'd4:       bmul = -{1'b0, R[66:1], 1'b0};
				3'd5, 3'd6: bmul = -{2'b00, R[66:1]};
				default:    bmul = '0;
			endcase
			total = 68'($signed({au[66], au}) >>> 2) + bmul;
		end
		if (root_full)
			total = {1'b0, root_t} + {1'b0, ~sl_eff};
		// Restoring divide: keep the trial on the previous slot's carry.
		if (sl_code == 3'b100) begin
			au_b  = (prev_c ? au : ATEMP) << 1;
			total = {1'b0, au_b} + {1'b0, ~ain} + 68'd1;
		end
	end

	wire [2:0] flags_now = {total[67], total[66], total[65]};
	// Sequencer data joins the frame output beats at 2fa and 2db (n53 alone, n87).
	wire [66:0] a_out = (frame_mode && ln[53] && !ln[54] && !ln[55] && ln[87]) ? (a | {1'b0, img_top, 34'd0}) : a;
	assign fp_new = pexp ? {S ^ D, !a[64], a[63:50], fp_cur[63:0]} : {fp_cur[79:64], a[65:2]};

	// Branch inputs from the state as the word began.
	logic cx, cy, cond_bad;
	always_comb begin
		cond_bad = 1'b0;
		cx = 1'b0;
		cy = 1'b0;
		case (ctx)
			4'b0000: begin cx = (F != 17'd0); cy = !terminal; end
			4'b0001: begin cx = (F[16:6] != 11'd0); cy = !F[0]; end
			// This word's Q sign (K - gap at 326), registered in q_flags and used in P.
			4'b0011: begin cx = q_flags[1]; cy = q_flags[1]; end
			4'b0100: begin cx = S ^ D; cy = V; end
			4'b0101: begin cx = C; cy = V; end
			4'b0110: begin cx = C; cy = !N; end
			4'b0111: begin cx = C; cy = !D; end
			4'b1000: begin cx = f_inrange; cy = V; end
			4'b1001: begin cx = ($signed(F) < 17'sd16383); cy = !N; end
			4'b1011: begin cx = 1'b1; cy = f_under; end
			4'b1101: begin cx = (mode_byte[7:6] != 2'd2); cy = (mode_byte[7:6] == 2'd0); end
			4'b1110: begin cx = fmt[1]; cy = fmt[0]; end
			4'b1111: begin cx = mode_byte[5]; cy = mode_byte[4]; end
			4'b1100: begin
				cx = no_norm;
				cond_bad = (mode != 3'b011);
			end
			default: cond_bad = 1'b1;
		endcase
	end

	// Low choice cy within base cx; mode 111 interchanges them and mode 110
	// tests cx between the A edges only.
	function automatic seq_edge_t pick(input logic px, input logic py);
		logic base, low;
		base = (mode == 3'b111) ? py : px;
		low  = (mode == 3'b111) ? px : py;
		if (mode == 3'b110)
			pick = seq_edge_t'(px ? EDGE_A14 : EDGE_A9);
		else
			pick = seq_edge_t'(base ? (low ? EDGE_A14 : EDGE_A9) : (low ? EDGE_B15 : EDGE_B10));
	endfunction

	wire a_same = (uword[15] == uword[10]);
	wire b_same = (uword[9] == uword[14]);
	wire all_same = a_same && b_same && (uword[24:16] == uword[8:0]) && (uword[15] == uword[9]);

	seq_edge_t edge_now;
	logic      edge_bad;
	always_comb begin
		logic taken;
		edge_now = EDGE_A9;
		edge_bad = 1'b0;
		taken    = 1'b0;
		case (mode)
			3'b010: begin
				if (!a_same) begin
					// Codes 0000, 0001 and 1000 split on Y alone.
					edge_now = pick((ctx == 4'b0000 || ctx == 4'b0001 || ctx == 4'b1000) ? 1'b1 : cx, cy);
					edge_bad = cond_bad;
				end else
					edge_now = seq_edge_t'(u10 ? EDGE_A9 : EDGE_A14);
			end
			3'b001, 3'b101: begin
				if (mode == 3'b101 || u10) begin
					taken    = (mode == 3'b001) ? cx : cy;
					edge_bad = cond_bad;
				end
				edge_now = seq_edge_t'(taken ? EDGE_A14 : EDGE_A9);
			end
			3'b011, 3'b111: begin
				if (!all_same) begin
					edge_now = pick(cx, cy);
					edge_bad = cond_bad;
				end
			end
			3'b110: begin
				edge_now = pick(cx, cy);
				edge_bad = cond_bad;
			end
			default: edge_now = seq_edge_t'((frame_mode || (a2_phase && no_norm)) ? EDGE_A14 : EDGE_A9);
		endcase
	end

	// K loads go to the sequencer's counter; n83 steps it at the end of the
	// word until K & 44 = 44.
	logic [7:0] k_load;
	logic       k_loaded;
	always_comb begin
		k_loaded = 1'b0;
		k_load   = k;
		if (!root_full) begin
			if (ls[77] && ls[63]) begin k_loaded = 1'b1; k_load = b[41:34]; end
			if (ls[65] && !ls[69]) begin k_loaded = 1'b1; k_load = cb; end
		end
		if (k_fwd) begin k_loaded = 1'b1; if (!(ls[65] && !ls[69])) k_load = cb; end
		k_we    = 1'b0;
		k_wdata = k_load;
		if (tick) begin
			k_we = k_loaded;
			if (!q && ln[83] && ((k_load & 8'h44) != 8'h44)) begin
				k_we    = 1'b1;
				k_wdata = k_load + 8'd1;
			end
		end
	end

	// FPSR condition codes from the state at word entry.
	wire        cc_high = (F >= 17'd16383) && (F < 17'h10000);
	wire [3:0]  cc_now  = {S ^ D, cc_high ? 1'b0 : (!C && no_norm), cc_high && !C, cc_high && C};
	logic [7:0] exc, accrued;
	always_comb begin
		exc = {1'b0, exc_mask, pending, inex1};
		accrued = '0;
		if (exc[7:5] != 3'd0) accrued[7] = 1'b1;
		if (exc[4])           accrued[6] = 1'b1;
		if (exc[3] && exc[1]) accrued[5] = 1'b1;
		if (exc[2])           accrued[4] = 1'b1;
		if (exc[4] || exc[1] || exc[0]) accrued[3] = 1'b1;
	end
	wire [31:0] fpsr_done = {4'd0, cc_valid ? fpcc : fpsr_r[27:24], q_valid ? quotient : fpsr_r[23:16],
		exc, fpsr_r[7:3] | accrued[7:3], 3'd0};

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			t_sign <= '0; t_exp <= '0; t_mant <= '0;
			L <= '0; R <= '0; ATEMP <= '0; SL <= '0; SR <= '0; au <= '0;
			F <= '0; J <= '0; aconst <= '0; mode_byte <= '0; count <= '0; selector <= '0;
			win <= '0; scan <= 1'b0; armed <= 1'b0; signfill <= 1'b0;
			C <= 1'b0; V <= 1'b0; N <= 1'b0; sticky <= 1'b0; no_norm <= 1'b0; S <= 1'b0; D <= 1'b0;
			entry_v <= 1'b0; terminal <= 1'b0; round_ix <= 1'b0;
			fmt <= '0; X <= '0; Y <= '0; prev_p <= '0; q_flags <= '0; ctl <= '0;
			out_full <= 1'b0; out_mask <= 1'b0; out_word <= '0; branch_r <= EDGE_A9;
			inex1 <= 1'b0; pending <= 1'b0; q_valid <= 1'b0; cc_valid <= 1'b0; fpsr_post <= 1'b0;
			exc_mask <= '0; quotient <= '0; fpcc <= '0; fpsr_r <= '0;
		end else if (SAVESTATE && ss_shift) begin
			{t_sign[3], t_exp[3], t_mant[3]} <= {ss_bits[SS_T3-2:0], ss_si};
		end else begin
			fpsr_post <= 1'b0;
			// A taken, cancelled or superseded output never reaches the next command.
			if (out_take || flush || begin_op)
				out_full <= 1'b0;
			// FRESTORE of an idle frame reloads T3.
			if (exc_op_we) begin
				case (exc_op_idx)
					2'd2: begin
						t_sign[3] <= exc_op_wdata[31];
						t_exp[3]  <= {{2{!exc_op_wdata[30]}}, !exc_op_wdata[30], exc_op_wdata[29:16], 50'd0};
					end
					2'd1: t_mant[3] <= {1'b0, exc_op_wdata, t_mant[3][33:0]};
					default: t_mant[3] <= {t_mant[3][66:34], exc_op_wdata, 2'b00};
				endcase
			end
			if (frame_begin)
				ctl[0] <= {cmd, 16'hffff};
			if (ctx_load) begin
				fpsr_r    <= fpsr;
				mode_byte <= ctx_pcw[15:8];
				pending   <= ctx_pcw[5];
				inex1     <= ctx_pcw[4];
				{C, V, N, no_norm} <= ctx_pcw[3:0];
				{X, Y}    <= ctx_flags[15:12];
				{sticky, signfill, armed, terminal} <= ctx_flags[11:8];
				prev_p    <= ctx_flags[7:5];
				exc_mask  <= ctx_flags[4:0];
				q_valid   <= ctx_status[15];
				quotient  <= ctx_status[14:7];
				cc_valid  <= ctx_status[6];
				fpcc      <= ctx_status[5:2];
				out_full  <= ctx_out[32];
				out_word  <= ctx_out[31:0];
				out_mask  <= 1'b0;
			end
			// A busy frame dumps these, so a new command starts them from zero
			// rather than from whatever the last one left.
			if (fresh) begin
				for (int i = 0; i < 3; i++) begin
					t_sign[i] <= 1'b0;
					t_exp[i]  <= '0;
					t_mant[i] <= '0;
				end
				{L, R, ATEMP, SL, SR} <= '0;
				{F, J, aconst, mode_byte, count, selector, win} <= '0;
				{scan, armed, signfill, C, V, N, sticky, no_norm, S, D} <= '0;
				{entry_v, terminal, round_ix, fmt, X, Y, prev_p} <= '0;
				{quotient, fpcc} <= '0;
			end
			if (begin_op) begin
				inex1 <= 1'b0;
				pending <= 1'b0;
				exc_mask <= '0;
				q_valid <= 1'b0;
				cc_valid <= 1'b0;
				fpsr_r <= fpsr;
			end
			if (tick) begin
				logic [16:0] f_next;
				logic [7:0]  j_next;
				logic [66:0] sl_next;
				logic        s_old, d_old, fb;
				logic        st_next;

				f_next  = F;
				j_next  = J;
				sl_next = sl_eff;
				if (root_full) begin
					ATEMP <= root_t;
					SR    <= SR << 2;
				end else begin
					// Writes take A in Q.
					if (q && pwr) begin
						case (bank)
							3'b111, 3'b101, 3'b110: begin
								if (t_held) begin
									for (int r = 0; r < 4; r++)
										if (r == 32'(t_idx)) begin
											if (pexp) begin
												t_sign[r] <= S ^ D;
												t_exp[r]  <= a;
											end else
												t_mant[r] <= a;
										end
								end
							end
							3'b011: begin
								out_full <= 1'b1;
								// n119:n120 = 10 with a 16-bit size marks the list mask (191).
								out_mask <= ln[119] && !ln[120] && sub == 2'b10;
								out_word <= pexp ? {S ^ D, a_out[64:34] ^ 31'h40000000} : a_out[65:34];
							end
							3'b010: begin
								for (int r = 0; r < 4; r++)
									if (r == 32'(sub)) begin
										if (pexp) begin
											t_sign[r] <= ln[99] && (S ^ D);
											t_exp[r]  <= a;
										end else
											t_mant[r] <= a;
									end
							end
							3'b001: begin
								case ({pexp, sub})
									3'b001: ctl[0] <= a[65:34];
									3'b010: ctl[1] <= a[65:34];
									3'b011: begin
										ctl[2] <= a[65:34];
										quotient <= {S ^ D, a[56:50]};
										q_valid <= 1'b1;
									end
									3'b100: if (!frame_mode) begin
										fpsr_r    <= a[65:34];
										fpsr_post <= 1'b1;
									end
									// FPCR and FPIAR belong to the CU, which never starts the
									// APU for control moves; only root 189 writes them here.
									3'b110: begin
										ctl[3] <= a[65:34];
										inex1 <= a[42];
									end
									3'b111: begin
										ctl[4] <= a[65:34];
										exc_mask <= a[48:44];
									end
									default: ;
								endcase
							end
							default: ;
						endcase
					end

					if (ls[104])
						L <= a;
					if (ls[89]) begin
						R <= b;
						signfill <= ln[88];
					end
					if (sl_code == 3'b100)
						ATEMP <= au_b;
					if (ls[23])
						ATEMP <= ls[16] ? b : au_b;
					case (sl_code)
						3'b001, 3'b011: sl_next = b;
						3'b101: sl_next = ain;
						3'b100: sl_next = {SL[65:0], prev_c};
						default: ;
					endcase
					// Digit advance appends the previous slot's carry.
					if (ls[37] && sl_code != 3'b100 && !root)
						sl_next = {sl_next[65:0], prev_c};
					scan <= ln[44] && ls[95];
					if (ln[44] && ls[95]) begin
						win <= SR[2:0];
						SR  <= SR >> 2;
					end
					if (ls[42])
						SR <= b;
					if (ls[95])
						count <= cb[6:0];
					if (ln[54] && aphase)
						aconst <= cb;
					if (!q && ln[80])
						mode_byte <= cb;
					if (ln[56] && ls[57] && (ln[57] != ln[58]))
						fmt <= cb[1:0];

					// F and J: bus capture, then CBUS load.
					if (ls[77] && ls[71])
						f_next = b[66:50];
					if (ls[77] && ls[75])
						j_next = b[49:42];
					if (ls[65] && ls[69])
						f_next = {9'd0, cb};
					else if (ls[69])
						j_next = cb;
				end
				SL <= sl_next;
				au <= total[66:0];
				if (q && ln[0])
					selector <= cb[6:0];

				if (q) begin
					q_flags  <= flags_now;
					branch_r <= edge_now;
					entry_v  <= V;
					// FPSR staging samples the incoming state.
					if (ln[110] && ln[115])
						pending <= ln[111] ? (pending | C) : C;
					if (ln[117] && ln[118]) begin
						fpcc <= cc_now;
						cc_valid <= 1'b1;
					end
					// Word effects after Q.
					if (ln[25]) begin V <= flags_now[1]; N <= flags_now[0]; end
					if (ln[26]) begin V <= prev_p[1]; N <= prev_p[0]; end
					if (ln[27]) C <= flags_now[2];
					if (ln[28]) C <= prev_p[2];
					if (ln[18]) begin
						round_ix <= inex;
						C <= inex;
					end
					st_next = sticky | booth_sticky;
					if (ln[29] && !ln[30])
						st_next = 1'b0;
					else if (ln[30] && !ln[29])
						st_next = sticky | booth_sticky | prev_p[2];
					sticky <= st_next;
					s_old = S;
					d_old = D;
					fb = ln[99] & (s_old ^ d_old);
					S <= (ln[101] ? fb : s_old) ^ ln[98];
					D <= ln[103] ? fb : d_old;
					if (ln[122] && ln[123]) begin X <= '0; Y <= '0; end
					else if (ln[122]) X <= X + 2'd1;
					else if (ln[123]) Y <= Y + 2'd1;
				end else begin
					prev_p <= flags_now;
					if (!root_full) begin
						if (ln[100]) S <= rd_info && rd_sign;
						if (ln[102]) D <= rd_info && rd_sign;
						sticky <= sticky | booth_sticky | (ln[29] && ln[30] && b[0]);
						if (ln[79])
							no_norm <= !(b[65] | ain[65]);
					end
					armed <= ln[52] && (ln[42] || ln[43]);
					// Counter steps follow the P loads; K ends at 63 for exits.
					if (ln[81])
						f_next = f_next + 17'd1;
					if (ln[82] && ((j_next & 8'h44) != 8'h44))
						j_next = j_next + 8'd1;
					terminal <= (k_load == 8'd63);
					if (ln[118] && !frame_mode) begin
						fpsr_r    <= fpsr_done;
						fpsr_post <= 1'b1;
					end
				end
				F <= f_next;
				J <= j_next;
			end
		end
	end

	// The operand port holds the slot until data is ready or the output is free.
	// An operand read waits before Q so a suspension always retries a whole word.
	wire in_word = !pwr && bank == 3'b011;
	assign wait_req   = (in_word && !in_valid) || (op_out && out_full && !out_take);
	assign in_take    = tick && op_in;
	assign out_valid  = out_full;
	assign out_data   = out_word;
	assign in_aux     = in_word && !ln[119] && ln[120];
	assign out_aux    = out_full && out_mask;
	assign img_pcw    = {mode_byte, 2'b00, pending, inex1, C, V, N, no_norm};
	assign img_flags  = {X, Y, sticky, signfill, armed, terminal, prev_p, exc_mask};
	assign img_status = {q_valid, quotient, cc_valid, fpcc, 2'b00};
	assign ctl010     = ctl[1];
	assign exc_op     = {t_sign[3], !t_exp[3][64], t_exp[3][63:50], 16'd0, t_mant[3][65:2]};
	assign fpsr_we    = fpsr_post;
	assign fpsr_wdata = fpsr_r;
	// Code 0011 decides in P from this word's Q flags; others were taken at Q.
	assign branch     = seq_edge_t'((ctx == 4'b0011) ? edge_now : branch_r);
	assign y_tag      = Y;
	assign a2_in      = {cmd[5:0] ^ 6'h15, Y ^ 2'd1, X ^ 2'd2, S, D};
	assign unknown    = tick && (port_bad || (q && edge_bad));
	// One write port: the register write of a Q slot, or the savestate engine.
	wire        fpr_wr = tick && !root_full && q && pwr && !t_held && !fp_hold
		&& (bank == 3'b111 || bank == 3'b101 || bank == 3'b110);
	wire        ss_wr  = ram_ss && ss_ram_we;
	wire [2:0]  fpr_wa = ss_wr ? ss_ram_addr : fp_idx;
	wire [79:0] fpr_wd = ss_wr ? ss_ram_wdata : fp_new;
	always_ff @(posedge clk_sys)
		if (ss_wr || (fpr_wr && !reset && !ram_ss))
			fpr[fpr_wa] <= fpr_wd;
	assign ss_ram_rdata = SAVESTATE ? fp_cur : '0;

	wire unused = &{1'b0, cmd[6], q_flags[0], ls, pc, round_ix, accrued[2:0], ctx_pcw[7:6], ctx_status[1:0],
		a_out[66], a_out[33:0]};
	assign ss_so      = SAVESTATE ? ss_bits[SS_T3-1] : ss_si;

endmodule
