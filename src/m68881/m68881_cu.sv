// MC68881 control unit: dialog state, response primitives, state frames and
// the FPCR, FPSR and FPIAR. Sources are MC68881UM, 2nd ed.:
// primitives Table 7-7, dialogs §7.5, format words p. 4-87 and Table 6-6,
// idle frame and BIU flags §6.4.2 and Table 6-4.
//
// The arithmetic side is the APU port. A started instruction takes operand
// longwords from in_data, gives results on out_data, writes the FPSR back and
// drops apu_busy when done.
module m68881_cu
	import m68881_pkg::*;
#(
	parameter bit         SAVESTATE = 1'b1,
	parameter logic [7:0] VERSION   = 8'h1f  // $1F or $3F (p. 6-34)
) (
	input  wire         clk_sys,
	input  wire         ce,
	input  wire         reset,

	input  wire         ev,
	input  wire         ev_write,
	input  wire [4:1]   ev_addr,      // CIR word; lanes give the byte
	input  wire [3:0]   ev_lanes,
	input  wire [31:0]  ev_data,
	output wire [15:0]  cu_response,
	output logic [15:0] cu_save,
	output wire [15:0]  cu_restore,
	output wire [31:0]  cu_operand,
	output wire [7:0]   cu_regsel,
	output wire         cu_hold_op,

	output wire         apu_start,
	output wire         apu_abort,
	output wire         apu_reset,
	output wire [15:0]  apu_cmd,
	output wire [7:0]   apu_mask,
	output wire [15:0]  fpcr,
	output wire [31:0]  fpsr,
	input  wire         apu_busy,
	output wire         save_req,     // busy FSAVE: stop at the next checkpoint
	output wire         restore_req,  // busy FRESTORE: run the restore routine
	input  wire         apu_saving,   // the APU's save beats are coming
	output wire         out_hold,     // operand register holds an unread result
	output wire         in_valid,
	output wire [31:0]  in_data,
	input  wire         in_take,
	input  wire         out_valid,
	input  wire [31:0]  out_data,
	output wire         out_take,
	input  wire         fpsr_we,
	input  wire [31:0]  fpsr_wdata,
	input  wire [95:0]  exc_op,       // exceptional operand, for the idle frame
	output logic        exc_op_we,
	output logic [1:0]  exc_op_idx,   // 2 = bits 95-64
	output logic [31:0] exc_op_wdata,

	input  wire         ss_shift,
	input  wire         ss_si,
	output wire         ss_so,
	output wire         ss_busy
);

	cu_state_t st;
	logic [CU_SS_BITS-1:0] st_bits;
	assign st_bits = st;

	// Table 7-7 encodings.
	function automatic logic [15:0] p_null(input logic ca, pc, ia, pf, tf);
		p_null = {ca, pc, 3'b001, 2'b00, ia, 6'b000000, pf, tf};
	endfunction

	function automatic logic [15:0] p_ea(input logic pc, dr, input logic [1:0] cls, input logic [7:0] len);
		p_ea = {1'b1, pc, dr, 2'b10, !dr, cls, len};
	endfunction

	function automatic logic [15:0] p_dn(input logic pc, input logic [2:0] n);
		p_dn = {1'b1, pc, 1'b0, 5'b01100, 5'b00000, n};
	endfunction

	function automatic logic [15:0] p_multi(input logic dr);
		p_multi = {1'b1, 1'b0, dr, 5'b00001, 8'h0c};
	endfunction

	function automatic logic [15:0] p_pre(input logic [7:0] vec);
		p_pre = {3'b000, 5'b11100, vec};
	endfunction

	function automatic logic [15:0] p_mid(input logic [7:0] vec);
		p_mid = {3'b000, 5'b11101, vec};
	endfunction

	// Operand length in bytes for a format field (Table 7-7 lengths).
	function automatic logic [7:0] fmt_len(input logic [2:0] fmt);
		case (fmt)
			3'd0, 3'd1:       fmt_len = 8'd4;  // L, S
			3'd4:             fmt_len = 8'd2;  // W
			3'd5:             fmt_len = 8'd8;  // D
			3'd6:             fmt_len = 8'd1;  // B
			default:          fmt_len = 8'd12; // X, P, P with dynamic k
		endcase
	endfunction

	function automatic logic [1:0] len_cls(input logic [7:0] len);
		len_cls = (len > 8'd4) ? 2'b10 : 2'b01;
	endfunction

	function automatic logic [3:0] count3(input logic [2:0] v);
		count3 = {3'b000, v[0]} + {3'b000, v[1]} + {3'b000, v[2]};
	endfunction

	function automatic logic [3:0] count8(input logic [7:0] v);
		count8 = 4'd0;
		for (int i = 0; i < 8; i++)
			count8 = count8 + {3'b000, v[i]};
	endfunction

	// Highest-priority enabled exception (Table 7-7 vectors).
	function automatic logic [7:0] exc_vec(input logic [7:2] e);
		if (e[7])                exc_vec = 8'h30; // BSUN
		else if (e[6])           exc_vec = 8'h36; // SNAN
		else if (e[5])           exc_vec = 8'h34; // OPERR
		else if (e[4])           exc_vec = 8'h35; // OVFL
		else if (e[3])           exc_vec = 8'h33; // UNFL
		else if (e[2])           exc_vec = 8'h32; // DZ
		else                     exc_vec = 8'h31; // INEX2, INEX1 (EXC PEND implies one)
	endfunction

	// Conditional predicates, §4.4. Bit 4 only adds BSUN on a NAN.
	function automatic logic cond_true(input logic [3:0] p, input logic n, z, nan);
		case (p)
			4'h0: cond_true = 1'b0;
			4'h1: cond_true = z;
			4'h2: cond_true = !(nan || z || n);
			4'h3: cond_true = z || !(nan || n);
			4'h4: cond_true = n && !(nan || z);
			4'h5: cond_true = z || (n && !nan);
			4'h6: cond_true = !(nan || z);
			4'h7: cond_true = !nan;
			4'h8: cond_true = nan;
			4'h9: cond_true = nan || z;
			4'ha: cond_true = nan || !(n || z);
			4'hb: cond_true = nan || z || !n;
			4'hc: cond_true = nan || (n && !z);
			4'hd: cond_true = nan || z || n;
			4'he: cond_true = !z;
			default: cond_true = 1'b1;
		endcase
	endfunction

	wire [2:0]  opclass  = st.cmd[15:13];
	wire [2:0]  fmt      = st.cmd[12:10];
	wire        fmovecr  = (opclass == 3'b010) && (fmt == 3'b111);
	wire        enabled  = (st.fpcr[15:8] != 8'h00);
	// Enabled exceptions; INEX2 and INEX1 share the lowest vector.
	wire [7:2]  pend_exc = st.fpsr[15:10] & st.fpcr[15:10];
	wire [7:0]  creg_len = {2'b00, count3(st.creg), 2'b00};
	// Twelve bytes per selected data register.
	wire [7:0]  fmm_len  = {2'b00, count8(st.mask), 2'b00} + {1'b0, count8(st.mask), 3'b000};
	wire        xin      = (st.phase == CU_XIN);
	wire        xout     = (st.phase == CU_XOUT);
	wire [7:0]  chunk    = (st.left > 8'd4) ? 8'd4 : st.left;
	// Lane holding the last byte of this longword's share of the transfer.
	// Byte and word immediates are left-aligned (Fig. 7-4).
	logic [1:0] last_lane;
	always_comb begin
		case (chunk)
			8'd1:    last_lane = 2'd3;
			8'd2:    last_lane = 2'd2;
			8'd3:    last_lane = 2'd1;
			default: last_lane = 2'd0;
		endcase
	end

	// A 16-bit CIR word; on an 8-bit port its high byte came in an earlier cycle.
	wire [15:0] ev_word = {(ev_write && !ev_lanes[3]) ? st.hi : ev_data[31:24], ev_data[23:16]};
	// A 16-bit CIR access acts when it includes the low byte, as the second of
	// two byte cycles on an 8-bit port (§10.5).
	wire        ev_cir_lsb = ev_lanes[2];
	wire        rd_resp  = ev && !ev_write && ev_addr[4:1] == CIR_RESPONSE && ev_cir_lsb;
	wire        rd_save  = ev && !ev_write && ev_addr[4:1] == CIR_SAVE && ev_cir_lsb;
	wire        rd_regs  = ev && !ev_write && ev_addr[4:1] == CIR_REGSEL && ev_cir_lsb;
	wire        wr_regs  = ev && ev_write && ev_addr[4:1] == CIR_REGSEL && ev_cir_lsb;
	wire        want_cmd = (st.phase == CU_IDLE) || (st.phase == CU_RUN);
	wire        op_acc   = ev && ev_addr[4:2] == 3'b100;
	wire        wr_ctl   = ev && ev_write && ev_addr[4:1] == CIR_CONTROL && ev_cir_lsb;
	wire        wr_rst   = ev && ev_write && ev_addr[4:1] == CIR_RESTORE && ev_cir_lsb;
	wire        wr_cmd   = ev && ev_write && ev_addr[4:1] == CIR_COMMAND && ev_cir_lsb;
	wire        wr_cond  = ev && ev_write && ev_addr[4:1] == CIR_CONDITION && ev_cir_lsb;
	wire        wr_ia    = ev && ev_write && ev_addr[4:2] == 3'b110;
	wire        chunk_end = op_acc && ev_lanes[last_lane];
	wire        frame_xfer = (xin || xout) && st.sink == SINK_FRAME;
	wire [15:0] fmt_idle   = {VERSION, 8'h18};
	wire [15:0] fmt_busy   = {VERSION, 8'hb4};
	// Busy frame: +b4 holds the BIU flags
	// and the dialog state, +b0 the operand register during a transfer or
	// else the response; +ac to +04 come from the APU's save routine.
	wire        in_xfer    = xin || xout;
	// A transfer moves at most 96 bytes, so left fits in seven bits.
	wire [15:0] dlg_state  = {st.phase, st.sink, st.regsel, st.left[6:0], st.full};
	// Idle frame flags word, low half: an operand transfer in
	// progress keeps its bytes left and control registers left, inverted so
	// an idle chip reads $FFFF; bit 0 clear marks a longword behind the
	// operand register.
	wire [15:0] idle_low   = ~{in_xfer ? st.left[6:0] : 7'd0, in_xfer ? st.creg : 3'd0, 5'd0, st.onext};
	// Busy frame longwords between +b0 and +04 pass to and from the APU.
	wire        frame_apu  = frame_xfer && st.fbusy && (xin ? st.left > 8'd4 : st.left < 8'd176);

	// FSAVE format word (p. 4-87). Not ready while the APU runs to a
	// checkpoint or, past the last one, to its end (§6.4.3).
	always_comb begin
		if (frame_xfer)
			cu_save = FMT_ILLEGAL;
		else if (st.null_st)
			cu_save = FMT_NULL;
		else if (apu_saving)
			cu_save = fmt_busy;
		else if (apu_busy || st.start || out_valid)
			cu_save = FMT_NOT_READY;
		else
			cu_save = fmt_idle;
	end

	// BIU flags, Fig. 6-6 and Table 6-4. Bits 19-16 follow the MC68882 frame (A-11).
	logic [2:0] flags_op;
	logic [3:0] flags_valid;
	always_comb begin
		if (st.pend || st.phase == CU_CMD)
			flags_op = st.cond ? 3'b001 : 3'b011;
		else if (xin)
			flags_op = 3'b100;
		else if (xout || st.phase == CU_EAOUT)
			flags_op = 3'b110;
		else
			flags_op = 3'b111;
		if (st.full)
			flags_valid = xout ? ~st.vb : 4'hf;
		else
			flags_valid = xin ? st.vb : 4'h0;
	end
	wire to_mem = (st.phase == CU_EAOUT) || (xout && st.sink == SINK_APU && opclass == 3'b011);
	wire [15:0] flags = {st.pv, flags_op, !st.exc, !to_mem, 2'b00, flags_valid, 4'b1110};

	// An idle frame saved while a finished store waits to be read carries
	// the result in the exceptional operand's place.
	wire        store_out  = opclass == 3'b011;
	// FMOVEM out keeps the APU's last longword the same way when it is
	// still behind the operand register; bit 0 of the flags word's low half
	// clear marks it.
	wire        mem_out    = opclass == 3'b111;
	// An instruction's last source longword reaches the APU three CLKs after
	// its write cycle ends, five for a double; earlier longwords pass straight on.
	wire        op_last    = st.sink == SINK_APU && opclass == 3'b010 && st.left == 8'd0;
	wire [1:0]  op_wait    = !op_last ? 2'd0 : (fmt == 3'b101) ? 2'd3 : 2'd1;
	wire        frame_res  = st.sflags[30:28] == 3'b110 && (store_out || (mem_out && !st.sflags[0]));
	/* verilator lint_off UNUSEDSIGNAL */
	wire [7:0]  out_done   = fmt_len(fmt) - st.left;
	/* verilator lint_on UNUSEDSIGNAL */
	wire [31:0] obuf_next  = (out_done[3:2] == 2'd0) ? st.obuf[0] : (out_done[3:2] == 2'd1) ? st.obuf[1] : st.obuf[2];

	// The longword a frame or control register transfer supplies next.
	logic [31:0] frame_word;
	always_comb begin
		case (st.frame)
			3'd0:    frame_word = st.sflags;
			3'd1:    frame_word = st.sopr;
			3'd2:    frame_word = frame_res ? st.obuf[2] : exc_op[31:0];
			3'd3:    frame_word = frame_res ? st.obuf[1] : exc_op[63:32];
			3'd4:    frame_word = frame_res ? st.obuf[0] : exc_op[95:64];
			default: frame_word = {st.cmd, 16'hffff};
		endcase
	end
	wire [31:0] creg_word = st.creg[2] ? {16'h0000, st.fpcr} : (st.creg[1] ? st.fpsr : st.fpiar);

	// Bytes of a register replaced by a CIR write on the given lanes.
	function automatic logic [31:0] merge(input logic [31:0] old, input logic [31:0] data, input logic [3:0] lanes);
		for (int i = 0; i < 4; i++)
			merge[8*i+:8] = lanes[i] ? data[8*i+:8] : old[8*i+:8];
	endfunction

	wire [31:0] opr_merged = merge(st.opr, ev_data, ev_lanes);
	// The highest control register still to move: FPCR, then FPSR, then FPIAR.
	wire [2:0]  creg_next = st.creg[2] ? {1'b0, st.creg[1:0]} : (st.creg[1] ? {2'b00, st.creg[0]} : 3'b000);

	always_comb begin
		exc_op_we    = 1'b0;
		exc_op_idx   = 2'd2 - (st.frame[1:0] - 2'd1);
		exc_op_wdata = opr_merged;
		if (xin && st.sink == SINK_FRAME && !st.fbusy && chunk_end && st.frame >= 3'd1 && st.frame <= 3'd3)
			exc_op_we = 1'b1;
	end

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			st         <= '0;
			st.null_st <= 1'b1;
			st.resp    <= PRIM_NULL_IDLE;
		end else if (SAVESTATE && ss_shift) begin
			st <= cu_state_t'({st_bits[CU_SS_BITS-2:0], ss_si});
		end else begin
			st.start   <= 1'b0;
			st.kill   <= 1'b0;
			st.apu_rst <= 1'b0;
			st.take    <= 1'b0;
			// The APU took the operand longword, whatever else this clock does.
			if (in_take)
				st.full <= 1'b0;
			if (ce && st.fage != 2'd3)
				st.fage <= st.fage + 2'd1;
			if (in_take || !st.full)
				st.fage <= 2'd0;
			if (!st.kill)
				st.rreq <= 1'b0;
			if (!apu_busy)
				st.sreq <= 1'b0;

			if (fpsr_we) begin
				st.fpsr <= fpsr_wdata & 32'h0fff_fff8;
				if ((fpsr_wdata[15:8] & st.fpcr[15:8]) != 8'h00)
					st.exc <= 1'b1;
			end

			if (wr_ia)
				st.fpiar <= merge(st.fpiar, ev_data, ev_lanes);
			if (ev && ev_write && !ev_addr[4] && ev_lanes[3])
				st.hi <= ev_data[31:24];

			// Abort or exception acknowledge (§7.2.2).
			if (wr_ctl) begin
				st.phase  <= CU_IDLE;
				st.resp   <= PRIM_NULL_IDLE;
				st.kill  <= 1'b1;
				st.exc    <= 1'b0;
				st.pv     <= 1'b0;
				st.pend   <= 1'b0;
				st.full   <= 1'b0;
				st.vb     <= 4'h0;
				st.left   <= 8'd0;
				st.regsel <= 1'b0;
				st.sreq   <= 1'b0;

			// FRESTORE format word (§7.2.4, Table 6-6).
			end else if (wr_rst) begin
				if (ev_word[15:8] == 8'h00) begin
					st         <= '0;
					st.null_st <= 1'b1;
					st.resp    <= PRIM_NULL_IDLE;
					st.restore <= ev_word;
					st.apu_rst <= 1'b1;
					st.kill   <= 1'b1;
				end else if (ev_word == fmt_idle || ev_word == fmt_busy) begin
					st.restore <= ev_word;
					st.kill   <= 1'b1;
					st.rreq   <= ev_word[7];
					st.fbusy  <= ev_word[7];
					st.onext  <= 1'b0;
					st.sreq   <= 1'b0;
					st.phase   <= CU_XIN;
					st.sink    <= SINK_FRAME;
					st.left    <= ev_word[7:0];
					st.frame   <= 3'd0;
					st.full    <= 1'b0;
					st.vb      <= 4'h0;
					st.pend    <= 1'b0;
					st.regsel  <= 1'b0;
				end else begin
					st.restore <= FMT_ILLEGAL;
				end

			// FSAVE: the format word just read decides (p. 4-87).
			end else if (rd_save) begin
				if (ev_word == FMT_NOT_READY && apu_busy)
					st.sreq <= 1'b1;
				if (ev_word == fmt_idle || ev_word == fmt_busy) begin
					st.sflags <= {flags, ev_word[7] ? dlg_state : idle_low};
					// Outside a transfer a busy frame keeps the response and the
					// command register, which may hold a queued command.
					st.sopr   <= (ev_word[7] && !in_xfer) ? {st.resp, st.cmd} : st.opr;
					st.fbusy  <= ev_word[7];
					st.sreq   <= 1'b0;
					st.phase  <= CU_XOUT;
					st.sink   <= SINK_FRAME;
					st.left   <= ev_word[7:0];
					st.frame  <= 3'd0;
					st.full   <= 1'b0;
					st.vb     <= 4'h0;
					st.regsel <= 1'b0;
				end

			// Command and condition writes (§7.2.6, §7.2.7).
			end else if (wr_cmd || wr_cond) begin
				st.null_st <= 1'b0;
				if (st.phase == CU_IDLE || st.phase == CU_RUN) begin
					st.cmd  <= ev_word;
					st.cond <= wr_cond;
					st.pend <= 1'b1;
					st.phase <= CU_WAIT;
					st.resp  <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
				end else begin
					st.pv    <= 1'b1;
					st.phase <= CU_EXC;
					st.resp  <= p_mid(VEC_PROTO);
				end

			// Protocol violations, §6.1.12: operand CIR accesses outside a
			// transfer or before the expected register select read, and register
			// select accesses while a command is expected.
			end else if ((op_acc && !((xin && ev_write) || (xout && !ev_write)))
					|| (op_acc && ev_write && st.regsel) || (wr_regs && want_cmd)) begin
				st.pv    <= 1'b1;
				st.phase <= CU_EXC;
				st.resp  <= p_mid(VEC_PROTO);

			end else if (rd_regs && !st.regsel) begin
				st.pv    <= 1'b1;
				st.phase <= CU_EXC;
				st.resp  <= p_mid(VEC_PROTO);

			end else begin
				if (rd_regs)
					st.regsel <= 1'b0;

				case (st.phase)
					// Begin a received command once the APU is idle (§7.2.6) and
					// its FPSR, which can set EXC PEND, has landed.
					CU_WAIT: begin
						if (!apu_busy && !st.start && !fpsr_we) begin
							st.pend  <= 1'b0;
							st.phase <= CU_CMD;
							if (st.cond) begin
								if (st.exc) begin
									st.pend  <= 1'b1;
									st.phase <= CU_EXC;
									st.resp  <= p_pre(exc_vec(pend_exc));
								end else if (st.cmd[5]) begin
									st.phase <= CU_EXC;
									st.resp  <= p_pre(VEC_FLINE);
								end else begin
									// BSUN on a NAN for predicates $10-$1F (§4.4.1).
									if (st.cmd[4] && st.fpsr[24]) begin
										st.fpsr <= st.fpsr | 32'h0000_8080;
									end
									if (st.cmd[4] && st.fpsr[24] && st.fpcr[15]) begin
										st.phase <= CU_EXC;
										st.resp  <= {1'b0, 1'b1, 1'b0, 5'b11100, VEC_BSUN};
									end else begin
										st.resp <= p_null(1'b0, 1'b0, 1'b0, 1'b0,
											cond_true(st.cmd[3:0], st.fpsr[27], st.fpsr[26], st.fpsr[24]));
									end
								end
							end else if (st.exc && opclass[2:1] != 2'b10 && opclass[2:1] != 2'b11) begin
								// FMOVEM and control moves ignore EXC PEND (p. 6-34). The
								// command stays received but not begun (Table 6-4). A
								// pending exception precedes an illegal command (§6.1.11).
								st.pend  <= 1'b1;
								st.phase <= CU_EXC;
								st.resp  <= p_pre(exc_vec(pend_exc));
							end else if (opclass == 3'b001) begin
								st.phase <= CU_EXC;
								st.resp  <= p_pre(VEC_FLINE);
							end else begin
								case (opclass)
									3'b000:  st.resp <= p_null(1'b0, enabled, 1'b1, 1'b0, 1'b0);
									3'b010:  st.resp <= fmovecr ? p_null(1'b0, enabled, 1'b1, 1'b0, 1'b0)
										: p_ea(enabled, 1'b0, len_cls(fmt_len(fmt)), fmt_len(fmt));
									3'b011:  st.resp <= (fmt == 3'b111) ? p_dn(enabled, st.cmd[6:4])
										: p_null(1'b1, enabled, 1'b1, 1'b0, 1'b0);
									3'b100: begin
										st.creg <= fmt;
										st.resp <= p_ea(1'b0, 1'b0,
											(count3(fmt) > 4'd1) ? 2'b10 : ((fmt == 3'b001) ? 2'b11 : 2'b01),
											{2'b00, count3(fmt), 2'b00});
									end
									3'b101: begin
										st.creg <= fmt;
										st.resp <= p_ea(1'b0, 1'b1,
											(count3(fmt) > 4'd1) ? 2'b10 : ((fmt == 3'b001) ? 2'b11 : 2'b01),
											{2'b00, count3(fmt), 2'b00});
									end
									default: begin
										st.mask <= st.cmd[7:0];
										st.resp <= st.cmd[11] ? p_dn(1'b0, st.cmd[6:4]) : p_multi(opclass[0]);
									end
								endcase
							end
						end
					end

					// The first primitive was read: start its service.
					CU_CMD: begin
						if (rd_resp && ev_word == st.resp) begin
							st.ocnt  <= 2'd0;
							st.onext <= 1'b0;
							st.left  <= 8'd0;
							st.full <= 1'b0;
							st.vb   <= 4'h0;
							if (st.cond) begin
								st.phase <= CU_IDLE;
								st.resp  <= PRIM_NULL_IDLE;
							end else begin
								case (opclass)
									3'b000: begin
										st.start <= 1'b1;
										st.exc   <= 1'b0;
										st.phase <= CU_RUN;
										st.resp  <= p_null(1'b0, 1'b0, 1'b1, 1'b0, 1'b0);
									end
									3'b010: begin
										st.start <= 1'b1;
										st.exc   <= 1'b0;
										if (fmovecr) begin
											st.phase <= CU_RUN;
											st.resp  <= p_null(1'b0, 1'b0, 1'b1, 1'b0, 1'b0);
										end else begin
											st.phase <= CU_XIN;
											st.sink  <= SINK_APU;
											st.left  <= fmt_len(fmt);
											st.resp  <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
										end
									end
									3'b011: begin
										st.start <= 1'b1;
										st.exc   <= 1'b0;
										st.resp  <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
										if (fmt == 3'b111) begin
											st.phase <= CU_XIN;
											st.sink  <= SINK_KFAC;
											st.left  <= 8'd4;
										end else begin
											st.phase <= CU_CONV;
										end
									end
									3'b100, 3'b101: begin
										st.phase <= cu_phase_t'(opclass[0] ? CU_XOUT : CU_XIN);
										st.sink  <= SINK_CREG;
										st.left  <= creg_len;
										st.resp  <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
									end
									default: begin
										st.resp <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
										if (st.cmd[11]) begin
											st.phase <= CU_XIN;
											st.sink  <= SINK_MASK;
											st.left  <= 8'd4;
										end else begin
											st.start  <= 1'b1;
											st.regsel <= 1'b1;
											st.phase  <= cu_phase_t'(opclass[0] ? CU_XOUT : CU_XIN);
											st.sink   <= SINK_APU;
											st.left   <= fmm_len;
										end
									end
								endcase
							end
						end
					end

					// Transfer multiple primitive after a dynamic list.
					CU_FMM: begin
						if (rd_resp && ev_word == st.resp) begin
							st.start  <= 1'b1;
							st.regsel <= 1'b1;
							st.phase  <= cu_phase_t'(opclass[0] ? CU_XOUT : CU_XIN);
							st.sink   <= SINK_APU;
							st.left   <= fmm_len;
							st.resp   <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
						end
					end

					// Store conversion: buffer the result so the APU can finish,
					// then post the transfer.
					CU_CONV: begin
						if (out_valid && !apu_saving && !st.take) begin
							case (st.ocnt)
								2'd0:    st.obuf[0] <= out_data;
								2'd1:    st.obuf[1] <= out_data;
								default: st.obuf[2] <= out_data;
							endcase
							st.ocnt <= st.ocnt + 2'd1;
							st.take <= 1'b1;
						end
						if (!apu_busy && !st.start && !st.take) begin
							st.phase <= CU_EAOUT;
							st.resp  <= p_ea(1'b0, 1'b1, len_cls(fmt_len(fmt)), fmt_len(fmt));
						end
					end

					CU_EAOUT: begin
						if (rd_resp && ev_word == st.resp) begin
							st.phase <= CU_XOUT;
							st.sink  <= SINK_APU;
							st.left  <= fmt_len(fmt);
							st.full  <= 1'b0;
							st.vb    <= 4'h0;
							st.resp  <= PRIM_NULL_IDLE;
						end
					end

					CU_RUN: begin
						st.resp <= p_null(1'b0, 1'b0, 1'b1, 1'b0, 1'b0);
						if (!apu_busy && !st.start) begin
							st.phase <= CU_IDLE;
							st.resp  <= PRIM_NULL_IDLE;
						end
					end

					CU_XIN: begin
						if (op_acc) begin
							st.opr <= opr_merged;
							st.vb  <= st.vb | ev_lanes;
						end
						if (chunk_end) begin
							st.vb   <= 4'h0;
							st.left <= st.left - chunk;
							case (st.sink)
								SINK_APU, SINK_KFAC: st.full <= 1'b1;
								SINK_FRAME: begin
									if (frame_apu)
										st.full <= 1'b1;
									else
										st.frame <= st.frame + 3'd1;
									if (!st.fbusy)
										case (st.frame)
											3'd1:    st.obuf[0] <= opr_merged;
											3'd2:    st.obuf[1] <= opr_merged;
											3'd3:    st.obuf[2] <= opr_merged;
											default: begin
											end
										endcase
								end
								SINK_MASK: st.mask <= opr_merged[7:0];
								SINK_CREG: begin
									st.creg <= creg_next;
									if (st.creg[2])
										st.fpcr <= opr_merged[15:0] & 16'hfff0;
									else if (st.creg[1])
										st.fpsr <= opr_merged & 32'h0fff_fff8;
									else
										st.fpiar <= opr_merged;
								end
								default: st.frame <= st.frame + 3'd1;
							endcase
							// The command register is the high half of +04.
							if (st.sink == SINK_FRAME && (st.fbusy ? st.left == 8'd180 : st.frame == 3'd0))
								st.cmd <= opr_merged[31:16];
						end
						// Transfer complete once the consumer holds the last longword.
						if (st.left == 8'd0 && !st.full) begin
							case (st.sink)
								SINK_APU: begin
									st.phase <= CU_RUN;
									st.resp  <= p_null(1'b0, 1'b0, 1'b1, 1'b0, 1'b0);
								end
								SINK_KFAC: begin
									st.phase <= CU_CONV;
								end
								SINK_MASK: begin
									st.phase <= CU_FMM;
									st.resp  <= p_multi(opclass[0]);
								end
								SINK_CREG: begin
									st.phase <= CU_IDLE;
									st.resp  <= PRIM_NULL_IDLE;
								end
								default: if (st.fbusy) begin
									// Busy frame: the dialog resumes where it was saved;
									// partly moved bytes and a dynamic list are not kept.
									st.null_st <= 1'b0;
									st.fbusy   <= 1'b0;
									st.pv      <= st.opr[31];
									st.exc     <= !st.opr[27];
									st.pend    <= !st.opr[30];
									st.cond    <= st.opr[30:28] == 3'b001;
									st.phase   <= cu_phase_t'(st.opr[15:12]);
									st.sink    <= cu_sink_t'(st.opr[11:9]);
									st.regsel  <= st.opr[8];
									st.left    <= {1'b0, st.opr[7:1]};
									st.full    <= st.opr[0];
									st.mask    <= st.cmd[7:0];
									st.opr     <= st.sopr;
									st.resp    <= st.sopr[31:16];
									if (st.opr[15:12] == CU_XIN || st.opr[15:12] == CU_XOUT) begin
										// Bytes moved in the open longword, from the flags (Table 6-4).
										st.vb   <= (st.opr[15:12] == CU_XIN) ? (st.opr[0] ? 4'h0 : st.opr[23:20])
											: (st.opr[0] ? ~st.opr[23:20] : 4'h0);
										st.resp <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
									end else begin
										st.cmd  <= st.sopr[15:0];
									end
								end else begin
									// Idle frame: operand register and BIU flags (A-8).
									st.null_st <= 1'b0;
									st.pv      <= st.opr[31];
									st.exc     <= !st.opr[27];
									st.pend    <= !st.opr[30];
									st.cond    <= st.opr[30:28] == 3'b001;
									st.opr     <= st.sopr;
									st.phase   <= cu_phase_t'(st.opr[30] ? CU_IDLE : CU_WAIT);
									st.resp    <= st.opr[30] ? PRIM_NULL_IDLE : p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
									// A finished store not yet read: post its transfer again.
									if (st.opr[30:28] == 3'b110 && store_out && st.opr[15:9] == 7'h7f) begin
										st.phase <= CU_EAOUT;
										st.resp  <= p_ea(1'b0, 1'b1, len_cls(fmt_len(fmt)), fmt_len(fmt));
									end else if ((st.opr[30:28] == 3'b100 || st.opr[30:28] == 3'b110) && st.opr[15:9] != 7'h7f) begin
										// A transfer cut by a fault continues where it stopped.
										// A store reloads from its buffer; FMOVEM out holds its
										// longword in the operand register.
										st.phase <= cu_phase_t'(st.opr[29] ? CU_XOUT : CU_XIN);
										st.sink  <= cu_sink_t'((opclass[2:1] == 2'b10) ? SINK_CREG : (!st.opr[29] && opclass[2:1] == 2'b11) ? SINK_MASK : SINK_APU);
										st.left  <= {1'b0, ~st.opr[15:9]};
										st.creg  <= ~st.opr[8:6];
										st.full  <= mem_out;
										st.vb    <= mem_out ? ~st.opr[23:20] : 4'h0;
										st.onext <= !st.opr[0];
										st.resp  <= p_null(1'b1, 1'b0, 1'b1, 1'b0, 1'b0);
									end
								end
							endcase
						end
						// The operand register image: idle +14, busy +b0.
						if (st.sink == SINK_FRAME && chunk_end && (st.fbusy ? st.left == 8'd8 : st.frame == 3'd4))
							st.sopr <= opr_merged;
					end

					CU_XOUT: begin
						if (!st.full && st.left != 8'd0) begin
							// Save beats belong to the frame, not to a transfer.
							if (st.sink == SINK_APU && store_out) begin
								st.opr  <= obuf_next;
								st.full <= 1'b1;
							end else if (st.sink == SINK_APU && st.onext) begin
								st.opr   <= st.obuf[0];
								st.full  <= 1'b1;
								st.onext <= 1'b0;
							end else if (st.sink == SINK_APU || frame_apu) begin
								if (out_valid && !st.take && !(st.sink == SINK_APU && apu_saving)) begin
									st.opr  <= out_data;
									st.full <= 1'b1;
									st.take <= 1'b1;
								end
							end else begin
								st.opr  <= (st.sink == SINK_FRAME) ? frame_word : creg_word;
								st.full <= 1'b1;
							end
						end
						// The APU has finished with its last longword still waiting.
						if (st.sink == SINK_APU && !store_out && st.full && !st.onext
								&& out_valid && !apu_busy && !st.take) begin
							st.obuf[0] <= out_data;
							st.onext   <= 1'b1;
							st.take    <= 1'b1;
						end
						if (op_acc)
							st.vb <= st.vb | ev_lanes;
						if (chunk_end) begin
							st.vb   <= 4'h0;
							st.full <= 1'b0;
							st.left <= st.left - chunk;
							if (st.sink == SINK_FRAME)
								st.frame <= st.frame + 3'd1;
							if (st.sink == SINK_CREG)
								st.creg <= creg_next;
						end
						if (st.left == 8'd0) begin
							case (st.sink)
								SINK_FRAME: begin
									// After a save the chip is idle with nothing pending (§7.5.3.1).
									st.phase <= CU_IDLE;
									st.resp  <= PRIM_NULL_IDLE;
									st.exc   <= 1'b0;
									st.pv    <= 1'b0;
									st.pend  <= 1'b0;
									st.fbusy <= 1'b0;
								end
								SINK_CREG: begin
									st.phase <= CU_IDLE;
									st.resp  <= PRIM_NULL_IDLE;
								end
								default: begin
									// End of a store: EXC PEND decides (p. 6-35).
									if (st.exc && opclass == 3'b011) begin
										st.phase <= CU_EXC;
										st.resp  <= p_mid(exc_vec(pend_exc));
									end else begin
										st.phase <= CU_RUN;
										st.resp  <= PRIM_NULL_IDLE;
									end
								end
							endcase
						end
					end

					default: begin
					end
				endcase
			end
		end
	end

	assign cu_response = st.resp;
	assign cu_restore  = st.restore;
	assign cu_operand  = st.opr;
	assign cu_regsel   = st.mask;
	assign cu_hold_op  = (xin && st.full) || (xout && !st.full);

	assign apu_start = st.start;
	assign apu_abort = st.kill;
	assign apu_reset = st.apu_rst;
	assign apu_cmd   = st.cmd;
	assign apu_mask  = st.mask;
	assign fpcr      = st.fpcr;
	assign fpsr      = st.fpsr;
	assign in_valid  = xin && st.full && st.fage >= op_wait && (st.sink == SINK_APU || st.sink == SINK_KFAC || st.sink == SINK_FRAME);
	// A store whose result is partly buffered finishes instead of saving.
	assign save_req    = st.sreq && !(st.phase == CU_CONV && st.ocnt != 2'd0);
	assign out_hold    = xout && st.sink == SINK_APU && st.full;
	assign restore_req = st.rreq && !st.kill;
	assign in_data   = st.opr;
	assign out_take  = st.take;

	assign ss_so   = SAVESTATE ? st_bits[CU_SS_BITS-1] : ss_si;
	// Any dialog phase is saved whole; only a pulse to the APU must land first.
	assign ss_busy = st.start || st.kill || st.take || st.apu_rst;

endmodule
