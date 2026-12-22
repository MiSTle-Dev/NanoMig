// tg68k_fpu.sv
//
// Coprocessor interface between the TG68K and an MC68881 (coprocessor ID 1).
//
// The CPU kernel hands every F-line instruction with coprocessor ID 1 over to
// this sequencer. While it is active the kernel only serves as a bus unit
// (cp_bus/cp_size/cp_addr/cp_wdata) and as the register file. The sequencer
// decodes the effective address, runs the MC68020 coprocessor dialogue with
// the FPU, which sits on a private 32 bit port, and finally returns the new PC
// or the exception to take.
//
// Supported: cpGEN with all response primitives of the MC68881, cpBcc, cpScc,
// cpDBcc, cpTRAPcc, cpSAVE and cpRESTORE with all MC68020 addressing modes.
// Not modelled: interrupts are only taken between instructions.

module tg68k_fpu (
	input             clk,
	input             reset,        // active high

	input             cp_active,
	input             cp_ce,
	input             cp_ack,
	input      [15:0] cp_opcode,
	input      [15:0] cp_word1,
	input      [31:0] cp_opc_pc,
	input             cp_super,
	input      [31:0] cp_rdata,
	input      [31:0] cp_reg,
	output reg  [1:0] cp_bus,
	output reg  [1:0] cp_size,
	output reg [31:0] cp_addr,
	output reg [31:0] cp_wdata,
	output reg  [3:0] cp_regnr,
	output reg        cp_regwr,
	output reg        cp_done,
	output reg        cp_trap,
	output reg  [3:0] cp_format,
	output reg  [7:0] cp_vector
);

localparam BUS_FETCH = 2'b00, BUS_IDLE = 2'b01, BUS_READ = 2'b10, BUS_WRITE = 2'b11;

// coprocessor interface registers
localparam CIR_RESPONSE = 5'h00, CIR_CONTROL = 5'h02, CIR_SAVE = 5'h04, CIR_RESTORE = 5'h06,
           CIR_COMMAND = 5'h0a, CIR_CONDITION = 5'h0e, CIR_OPERAND = 5'h10, CIR_REGSEL = 5'h14,
           CIR_INSTADDR = 5'h18;

localparam VEC_CHK = 8'd7, VEC_PRIV = 8'd8, VEC_FLINE = 8'd11, VEC_FORMAT = 8'd14;

typedef enum logic [5:0] {
	S_IDLE, S_START, S_DONE, S_TRAP, S_ABORT,
	S_RESP, S_RESP2, S_PRIM,
	S_EA, S_EA_AN, S_EA_D16, S_EA_ABSH, S_EA_ABSL, S_EA_EXT, S_EA_FULL, S_EA_BASE, S_EA_XN,
	S_EA_BDH, S_EA_BDL, S_EA_IND, S_EA_XN2, S_EA_ODH, S_EA_ODL, S_EA_WB,
	S_XFER, S_XIN, S_XOUT, S_XNEXT, S_XWB, S_REGIN, S_REGOUT, S_REGOUT2,
	S_MULTI, S_MULTI2, S_SINGLE,
	S_COND, S_BCC, S_BCCL, S_SCC, S_SCCREG, S_DBCC, S_DBCC2, S_DBCC3,
	S_SAVE, S_SAVE2, S_SAVE3, S_REST, S_REST2, S_REST3
} state_t;
state_t state, ret;     // ret: where to go once the effective address is known

// ---------------------------------------------------------------- FPU port
reg         f_req, f_as_n, f_rw, f_ph;
reg   [4:0] f_a;
reg  [31:0] f_wd, f_rd;
reg         f_ack;
reg   [1:0] f_st;
wire [31:0] f_do;
wire  [1:0] f_dsack_n, f_dsack_oe;
wire        f_dsack = |(f_dsack_oe & ~f_dsack_n);

always @(posedge clk) begin
	f_ph  <= ~f_ph;
	f_ack <= 1'b0;
	if (reset) begin
		f_ph   <= 1'b0;
		f_st   <= 2'd0;
		f_as_n <= 1'b1;
	end else case (f_st)
		2'd0: if (f_req & ~f_ack) begin
			f_as_n <= 1'b0;
			f_st   <= 2'd1;
		end
		2'd1: if (f_dsack) begin
			f_rd   <= f_do;
			f_as_n <= 1'b1;
			f_st   <= 2'd2;
		end
		default: if (~f_dsack) begin
			f_ack <= 1'b1;
			f_st  <= 2'd0;
		end
	endcase
end

m68881 #(.SAVESTATE(1'b0)) fpu (
	.clk_sys(clk), .ce(f_ph), .ce_n(~f_ph), .reset_n(~reset),
	.a({f_a[4:1], 1'b1}), .size_n(1'b1), .as_n(f_as_n), .cs_n(f_as_n), .r_w(f_rw), .ds_n(f_as_n),
	.d_i(f_wd), .d_o(f_do), .d_oe(), .dsack_n_o(f_dsack_n), .dsack_n_oe(f_dsack_oe), .sense_n(),
	.ss_shift(1'b0), .ss_si(1'b0), .ss_so(), .ss_busy(), .ss_ram(1'b0), .ss_ram_addr(3'd0),
	.ss_ram_we(1'b0), .ss_ram_wdata(80'd0), .ss_ram_rdata()
);

// --------------------------------------------------------------- sequencer
reg  [15:0] op, word1, ext, prim;
reg  [31:0] opc_pc, pc;         // pc: next extension word
reg  [31:0] ea, ea_t;           // operand address, intermediate address
reg  [31:0] an_new;             // new value for (An)+ / -(An) at the end
reg  [31:0] data;
reg   [7:0] len, left;          // operand length, bytes still to move
reg   [3:0] count;              // FMOVEM registers still to move
reg         dir;                // 1: FPU -> CPU
reg         cond;               // conditional instruction
reg         tf;                 // condition true
reg         multi, frame;       // FMOVEM / FSAVE, FRESTORE transfer
reg         restore;
reg         pc_sent;            // instruction address already written
reg         an_wb;              // write an_new when the transfer is complete
reg         bus_busy, rf_wait;
reg   [1:0] phase;

wire  [2:0] mode = op[5:3];
wire  [2:0] rn   = op[2:0];
wire        ea_dn  = mode == 3'd0;
wire        ea_an  = mode == 3'd1;
wire        ea_reg = ea_dn | ea_an;
wire        ea_ill = (mode == 3'd7) && (rn > 3'd4);
wire        ea_imm = (mode == 3'd7) && (rn == 3'd4);
wire        ea_pcr = (mode == 3'd7) && (rn[2:1] == 2'b01);
wire        ea_post = mode == 3'd3;
wire        ea_pre  = mode == 3'd4;
wire        ea_memalt  = !ea_reg && !(mode == 3'd7 && rn > 3'd1);
wire        ea_control = !ea_reg && !ea_post && !ea_pre && !ea_imm && !ea_ill;

// valid effective address classes of the evaluate-and-transfer primitive
function automatic logic class_ok(input logic [2:0] cls);
	case (cls)
		3'd0:    class_ok = ea_control & ea_memalt;
		3'd1:    class_ok = ea_dn | ea_memalt;
		3'd2:    class_ok = ea_memalt;
		3'd3:    class_ok = ea_reg | ea_memalt;
		3'd4:    class_ok = ea_control;
		3'd5:    class_ok = !ea_an & !ea_ill;
		3'd6:    class_ok = !ea_reg & !ea_ill;
		default: class_ok = !ea_ill;
	endcase
endfunction

// bus access size for the next bytes of an operand
function automatic logic [1:0] bus_size(input logic [7:0] n);
	bus_size = (n == 8'd1) ? 2'b00 : (n == 8'd2) ? 2'b01 : 2'b10;
endfunction

function automatic logic [31:0] sx(input logic [15:0] w);
	sx = {{16{w[15]}}, w};
endfunction

// index register value, scaled
wire [31:0] xn = (ext[11] ? cp_reg : sx(cp_reg[15:0])) << ext[10:9];
// bytes in this longword of a transfer
wire  [2:0] chunk = (left > 8'd4) ? 3'd4 : left[2:0];
// address step of (An)+ and -(An); the stack pointer stays even
wire  [7:0] step  = (len == 8'd1 && rn == 3'd7) ? 8'd2 : len;
wire  [4:0] ones8 = {4'd0, f_rd[24]} + {4'd0, f_rd[25]} + {4'd0, f_rd[26]} + {4'd0, f_rd[27]}
                  + {4'd0, f_rd[28]} + {4'd0, f_rd[29]} + {4'd0, f_rd[30]} + {4'd0, f_rd[31]};

// a request to the CPU kernel is taken with cp_ce and answered with cp_ack
task automatic bus(input logic [1:0] kind, input logic [1:0] size, input logic [31:0] addr);
	cp_bus   <= kind;
	cp_size  <= size;
	cp_addr  <= addr;
	bus_busy <= 1'b1;
endtask

task automatic fetch(input state_t next);
	bus(BUS_FETCH, 2'b01, pc);
	pc    <= pc + 32'd2;
	state <= next;
endtask

task automatic rreg(input logic [3:0] nr, input state_t next);
	cp_regnr <= nr;
	rf_wait  <= 1'b1;
	phase    <= 2'd0;
	state    <= next;
endtask

task automatic wreg(input logic [3:0] nr, input logic [31:0] value);
	cp_regnr <= nr;
	cp_wdata <= value;
	rf_wait  <= 1'b1;
	phase    <= 2'd2;
endtask

task automatic fpu_rd(input logic [4:0] a);
	f_a <= a; f_rw <= 1'b1; f_req <= 1'b1;
endtask

task automatic fpu_wr(input logic [4:0] a, input logic [31:0] d);
	f_a <= a; f_rw <= 1'b0; f_wd <= d; f_req <= 1'b1;
endtask

task automatic trap(input logic [7:0] vec, input logic [3:0] format, input logic [31:0] ret_pc);
	cp_vector <= vec;
	cp_format <= format;
	cp_trap   <= 1'b1;
	cp_addr   <= ret_pc;
	state     <= S_DONE;
endtask

// all requests are finished
wire ready = !bus_busy && !rf_wait && !f_req;

always @(posedge clk) begin
	if (reset) begin
		state    <= S_IDLE;
		cp_bus   <= BUS_IDLE;
		cp_regwr <= 1'b0;
		cp_done  <= 1'b0;
		cp_trap  <= 1'b0;
		bus_busy <= 1'b0;
		rf_wait  <= 1'b0;
		f_req    <= 1'b0;
		f_rw     <= 1'b1;
	end else begin
		// request handshakes
		if (cp_ce)
			cp_bus <= BUS_IDLE;
		if (cp_ack) begin
			bus_busy <= 1'b0;
			data     <= cp_rdata;
		end
		if (f_ack)
			f_req <= 1'b0;
		// The register file latches the address with one enable and delivers
		// or takes the data with the next one.
		if (rf_wait && cp_ce) case (phase)
			2'd0:    begin rf_wait <= 1'b0; end
			2'd2:    begin cp_regwr <= 1'b1; phase <= 2'd3; end
			default: begin cp_regwr <= 1'b0; rf_wait <= 1'b0; end
		endcase

		if (ready) case (state)
			S_IDLE: if (cp_active && !cp_done) begin
				op      <= cp_opcode;
				word1   <= cp_word1;
				opc_pc  <= cp_opc_pc;
				pc      <= cp_opc_pc + 32'd4;
				cp_trap <= 1'b0;
				pc_sent <= 1'b0;
				cond    <= 1'b0;
				multi   <= 1'b0;
				frame   <= 1'b0;
				restore <= 1'b0;
				an_wb   <= 1'b0;
				tf      <= 1'b0;
				state   <= S_START;
			end

			S_START: case (op[8:6])
				3'd0: begin                                   // cpGEN
					fpu_wr(CIR_COMMAND, {word1, word1});
					state <= S_RESP;
				end
				3'd1: begin                                   // cpScc, cpDBcc, cpTRAPcc
					cond <= 1'b1;
					if (ea_dn || ea_an || ea_memalt || (mode == 3'd7 && rn >= 3'd2 && rn <= 3'd4)) begin
						fpu_wr(CIR_CONDITION, {word1, word1});
						state <= S_RESP;
					end else
						trap(VEC_FLINE, 4'd0, opc_pc);
				end
				3'd2, 3'd3: begin                             // cpBcc
					cond <= 1'b1;
					fpu_wr(CIR_CONDITION, {10'd0, op[5:0], 10'd0, op[5:0]});
					state <= S_RESP;
				end
				3'd4: begin                                   // cpSAVE
					pc    <= opc_pc + 32'd2;
					frame <= 1'b1;
					dir   <= 1'b1;
					if (!((ea_control && ea_memalt) || ea_pre))
						trap(VEC_FLINE, 4'd0, opc_pc);
					else if (!cp_super)
						trap(VEC_PRIV, 4'd0, opc_pc);
					else begin
						fpu_rd(CIR_SAVE);
						state <= S_SAVE;
					end
				end
				3'd5: begin                                   // cpRESTORE
					pc      <= opc_pc + 32'd2;
					frame   <= 1'b1;
					restore <= 1'b1;
					dir     <= 1'b0;
					len     <= 8'd4;
					ret     <= S_REST;
					if (!(ea_control || ea_post))
						trap(VEC_FLINE, 4'd0, opc_pc);
					else if (!cp_super)
						trap(VEC_PRIV, 4'd0, opc_pc);
					else
						state <= S_EA;
				end
				default: trap(VEC_FLINE, 4'd0, opc_pc);
			endcase

			S_DONE: begin
				if (cp_done && cp_ce) begin
					cp_done <= 1'b0;
					state   <= S_IDLE;
				end else
					cp_done <= 1'b1;
			end

			// protocol violation or invalid addressing mode: abort the FPU, F-line trap
			S_ABORT: begin
				fpu_wr(CIR_CONTROL, 32'h0001_0001);
				state <= S_TRAP;
			end
			S_TRAP: trap(restore ? VEC_FORMAT : VEC_FLINE, 4'd0, opc_pc);

			// ---------------------------------------------- response primitives
			S_RESP: begin
				fpu_rd(CIR_RESPONSE);
				state <= S_RESP2;
			end
			S_RESP2: begin
				prim    <= f_rd[31:16];
				dir     <= f_rd[29];
				len     <= f_rd[23:16];
				pc_sent <= pc_sent | f_rd[30];
				if (f_rd[30] && !pc_sent)
					fpu_wr(CIR_INSTADDR, opc_pc);
				state   <= S_PRIM;
			end
			S_PRIM: casez (prim[12:8])
				5'b0100?:                                     // null
					if (prim[15])
						state <= S_RESP;
					else if (cond) begin
						tf    <= prim[0];
						state <= S_COND;
					end else begin
						cp_addr <= pc;
						state   <= S_DONE;
					end
				5'b10???: begin                               // evaluate <ea> and transfer data
					if (!class_ok(prim[10:8]) || (dir && !(ea_reg || ea_memalt))
						|| (ea_reg && len != 8'd1 && len != 8'd2 && len != 8'd4))
						state <= S_ABORT;
					else if (ea_reg) begin
						left <= len;
						rreg({ea_an, rn}, dir ? S_REGOUT : S_REGIN);
					end else begin
						ret   <= S_XFER;
						state <= S_EA;
					end
				end
				5'b01100: begin                               // transfer single CPU register
					len  <= 8'd4;
					left <= 8'd4;
					rreg(prim[3:0], dir ? S_REGOUT : S_REGIN);
				end
				5'b00001: begin                               // transfer multiple coprocessor registers
					multi <= 1'b1;
					if (dir ? !((ea_control && ea_memalt) || ea_pre) : !(ea_control || ea_post))
						state <= S_ABORT;
					else begin
						fpu_rd(CIR_REGSEL);
						state <= S_MULTI;
					end
				end
				5'b11100, 5'b11101, 5'b11110: begin           // take exception
					fpu_wr(CIR_CONTROL, 32'h0002_0002);
					state <= S_SINGLE;
				end
				default: state <= S_ABORT;
			endcase
			S_SINGLE: case (prim[9:8])
				2'b00:   trap(prim[7:0], 4'd0, opc_pc);
				2'b01:   trap(prim[7:0], 4'd9, pc);
				default: trap(prim[7:0], 4'd2, pc);
			endcase

			// --------------------------------------------- effective address
			S_EA: case (mode)
				3'd2, 3'd3, 3'd4: rreg({1'b1, rn}, S_EA_AN);
				3'd5:             fetch(S_EA_D16);
				3'd6:             fetch(S_EA_EXT);
				default: case (rn)
					3'd0: fetch(S_EA_ABSL);
					3'd1: fetch(S_EA_ABSH);
					3'd2: fetch(S_EA_D16);
					3'd3: fetch(S_EA_EXT);
					default: begin                            // immediate, a byte is the low half of a word
						ea    <= pc + {31'd0, len == 8'd1};
						pc    <= pc + {24'd0, len + {7'd0, len[0]}};
						state <= ret;
					end
				endcase
			endcase
			S_EA_AN: begin
				if (ea_pre && !(multi)) begin
					ea     <= cp_reg - {24'd0, step};
					an_new <= cp_reg - {24'd0, step};
				end else begin
					ea     <= cp_reg;
					an_new <= cp_reg + {24'd0, step};
				end
				an_wb <= ea_pre || ea_post;
				state <= ret;
			end
			S_EA_D16: begin
				ea_t <= sx(data[15:0]);
				// the PC of a PC relative address is that of the extension word
				if (ea_pcr) begin
					ea    <= pc - 32'd2 + sx(data[15:0]);
					state <= ret;
				end else
					rreg({1'b1, rn}, S_EA_WB);
			end
			S_EA_WB: begin
				ea    <= cp_reg + ea_t;
				state <= ret;
			end
			S_EA_ABSH: begin
				ea[31:16] <= data[15:0];
				fetch(S_EA_ODL);
			end
			S_EA_ABSL: begin
				ea    <= sx(data[15:0]);
				state <= ret;
			end
			S_EA_EXT: begin
				ext   <= data[15:0];
				ea    <= pc - 32'd2;
				ea_t  <= 32'd0;
				if (ea_pcr)
					rreg(data[15:12], S_EA_FULL);
				else
					rreg({1'b1, rn}, S_EA_BASE);
			end
			S_EA_BASE: begin
				ea <= cp_reg;
				rreg(ext[15:12], S_EA_FULL);
			end
			S_EA_FULL: begin                                  // ea = base, cp_reg = index
				if (!ext[8]) begin
					ea    <= ea + {{24{ext[7]}}, ext[7:0]};
					ea_t  <= xn;
					state <= S_EA_XN;
				end else begin
					if (ext[7]) ea <= 32'd0;
					ea_t <= ext[6] ? 32'd0 : xn;
					case (ext[5:4])
						2'b10:   fetch(S_EA_BDL);
						2'b11:   fetch(S_EA_BDH);
						default: state <= S_EA_IND;
					endcase
				end
			end
			S_EA_XN: begin
				ea    <= ea + ea_t;
				state <= ret;
			end
			S_EA_BDH: begin
				ea[31:16] <= ea[31:16] + data[15:0];
				fetch(S_EA_BDL);
			end
			S_EA_BDL: begin
				ea    <= ea + ((ext[5:4] == 2'b11) ? {16'd0, data[15:0]} : sx(data[15:0]));
				state <= S_EA_IND;
			end
			S_EA_IND:
				if (ext[1:0] == 2'b00)                        // no memory indirection
					state <= S_EA_XN;
				else if (ext[2]) begin                        // postindexed
					bus(BUS_READ, 2'b10, ea);
					state <= S_EA_XN2;
				end else begin                                // preindexed
					ea    <= ea + ea_t;
					ea_t  <= 32'd0;
					ext[2] <= 1'b1;
				end
			S_EA_XN2: begin
				ea <= data + ea_t;
				case (ext[1:0])
					2'b10:   fetch(S_EA_ODL);
					2'b11:   fetch(S_EA_ODH);
					default: state <= ret;
				endcase
			end
			S_EA_ODH: begin
				ea[31:16] <= ea[31:16] + data[15:0];
				fetch(S_EA_ODL);
			end
			S_EA_ODL: begin                                   // also low word of an absolute long address
				if (mode == 3'd7 && rn == 3'd1)
					ea[15:0] <= data[15:0];
				else
					ea <= ea + ((ext[1:0] == 2'b11) ? {16'd0, data[15:0]} : sx(data[15:0]));
				state <= ret;
			end

			// ----------------------------------------------- operand transfer
			S_REGIN: begin                                    // register to FPU, left aligned
				fpu_wr(CIR_OPERAND, (len == 8'd1) ? {cp_reg[7:0], 24'd0} : (len == 8'd2) ? {cp_reg[15:0], 16'd0} : cp_reg);
				state <= S_RESP;
			end
			S_REGOUT: begin
				fpu_rd(CIR_OPERAND);
				state <= S_REGOUT2;
			end
			S_REGOUT2: begin
				wreg(cp_regnr, (len == 8'd1) ? {cp_reg[31:8], f_rd[31:24]} : (len == 8'd2) ? {cp_reg[31:16], f_rd[31:16]} : f_rd);
				state <= S_RESP;
			end

			S_XFER: begin
				left <= len;
				if (dir) begin
					fpu_rd(CIR_OPERAND);
					state <= S_XOUT;
				end else begin
					bus(BUS_READ, bus_size(len), ea);
					state <= S_XIN;
				end
			end
			S_XIN: begin                                      // memory to FPU
				fpu_wr(CIR_OPERAND, (left == 8'd1) ? {data[7:0], 24'd0} : (left == 8'd2) ? {data[15:0], 16'd0} : data);
				state <= S_XNEXT;
			end
			S_XOUT: begin                                     // FPU to memory
				bus(BUS_WRITE, bus_size(left), ea);
				cp_wdata <= (chunk == 3'd1) ? {24'd0, f_rd[31:24]} : (chunk == 3'd2) ? {16'd0, f_rd[31:16]} : f_rd;
				state <= S_XNEXT;
			end
			S_XNEXT: begin
				left <= left - {5'd0, chunk};
				ea   <= (frame && dir) ? ea - 32'd4 : ea + 32'd4;
				if (left > 8'd4) begin
					if (dir) begin
						fpu_rd(CIR_OPERAND);
						state <= S_XOUT;
					end else begin
						bus(BUS_READ, 2'b10, ea + 32'd4);
						state <= S_XIN;
					end
				end else if (multi && count != 4'd1) begin
					count <= count - 4'd1;
					if (ea_pre) begin
						an_new <= an_new - 32'd12;
						ea     <= an_new - 32'd12;
					end
					state <= S_XFER;
				end else
					state <= S_XWB;
			end
			S_XWB: begin                                      // update An, back to the dialogue
				if (an_wb)
					wreg({1'b1, rn}, an_new);
				an_wb <= 1'b0;
				if (frame || cond) begin
					cp_addr <= pc;
					state   <= S_DONE;
				end else
					state   <= S_RESP;
			end

			S_MULTI: begin                                    // register list, 12 bytes per register
				count <= ones8[3:0];
				len   <= 8'd12;
				ret   <= S_MULTI2;
				state <= S_EA;
			end
			S_MULTI2: begin
				if (count == 4'd0) begin
					an_wb <= 1'b0;
					state <= S_XWB;
				end else begin
					if (ea_pre) begin
						an_new <= ea - 32'd12;
						ea     <= ea - 32'd12;
					end else
						an_new <= ea + {24'd0, count, 4'd0} - {26'd0, count, 2'd0};
					state <= S_XFER;
				end
			end

			// ------------------------------------------ conditional instructions
			S_COND: case (op[8:6])
				3'd2: begin                                   // cpBcc.W
					cp_addr <= tf ? opc_pc + 32'd2 + sx(word1) : pc;
					state   <= S_DONE;
				end
				3'd3: fetch(S_BCCL);
				default:
					if (ea_an)
						fetch(S_DBCC);
					else if (mode == 3'd7 && rn >= 3'd2) begin    // cpTRAPcc
						cp_addr <= pc + ((rn == 3'd2) ? 32'd2 : (rn == 3'd3) ? 32'd4 : 32'd0);
						if (tf)
							trap(VEC_CHK, 4'd2, pc + ((rn == 3'd2) ? 32'd2 : (rn == 3'd3) ? 32'd4 : 32'd0));
						state   <= S_DONE;
					end else begin
						len  <= 8'd1;
						left <= 8'd1;
						ret  <= S_SCC;
						if (ea_dn) rreg({1'b0, rn}, S_SCCREG);
						else       state <= S_EA;
					end
			endcase
			S_BCCL: begin
				cp_addr <= tf ? opc_pc + 32'd2 + {word1, data[15:0]} : pc;
				state   <= S_DONE;
			end
			S_SCC: begin
				bus(BUS_WRITE, 2'b00, ea);
				cp_wdata <= {32{tf}};
				state    <= S_XWB;
			end
			S_SCCREG: begin
				wreg({1'b0, rn}, {cp_reg[31:8], {8{tf}}});
				state <= S_XWB;
			end
			S_DBCC:                                           // data = displacement, relative to its own address
				if (tf) begin
					cp_addr <= pc;
					state   <= S_DONE;
				end else
					rreg({1'b0, rn}, S_DBCC2);
			S_DBCC2: begin
				wreg({1'b0, rn}, {cp_reg[31:16], cp_reg[15:0] - 16'd1});
				tf    <= cp_reg[15:0] == 16'd0;               // counter expired
				state <= S_DBCC3;
			end
			S_DBCC3: begin
				cp_addr <= tf ? pc : pc - 32'd2 + sx(data[15:0]);
				state   <= S_DONE;
			end

			// ------------------------------------------------- FSAVE, FRESTORE
			S_SAVE: case (f_rd[31:24])
				8'h01: fpu_rd(CIR_SAVE);                      // not ready, come again
				8'h02: begin
					restore <= 1'b1;                          // format error
					state   <= S_ABORT;
				end
				default: begin
					len  <= (f_rd[31:24] == 8'h00) ? 8'd4 : f_rd[23:16] + 8'd4;
					prim <= f_rd[31:16];
					ret  <= S_SAVE2;
					state <= S_EA;
				end
			endcase
			S_SAVE2: begin                                    // format word, then the frame from its end
				bus(BUS_WRITE, 2'b10, ea);
				cp_wdata <= {prim, 16'd0};
				left     <= len - 8'd4;
				ea       <= ea + {24'd0, len} - 32'd4;
				state    <= S_SAVE3;
			end
			S_SAVE3:
				if (left == 8'd0)
					state <= S_XWB;
				else begin
					fpu_rd(CIR_OPERAND);
					state <= S_XOUT;
				end
			S_REST: begin
				bus(BUS_READ, 2'b10, ea);
				state <= S_REST2;
			end
			S_REST2: begin
				fpu_wr(CIR_RESTORE, {data[31:16], data[31:16]});
				state <= S_REST3;
				phase <= 2'd0;
			end
			S_REST3:
				if (phase == 2'd0) begin                      // the FPU answers with the format word
					fpu_rd(CIR_RESTORE);
					phase <= 2'd1;
				end else if (f_rd[31:16] != data[31:16])
					state <= S_ABORT;
				else if (data[31:24] == 8'h00)
					state <= S_XWB;
				else begin
					left   <= data[23:16];
					an_new <= an_new + {24'd0, data[23:16]};
					bus(BUS_READ, 2'b10, ea + 32'd4);
					ea     <= ea + 32'd4;
					state  <= S_XIN;
				end

			default: state <= S_IDLE;
		endcase
	end
end

endmodule
