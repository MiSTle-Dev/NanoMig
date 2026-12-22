// MC68881 bus interface unit: CIR decode, port sizing, data lanes and DSACK
// (MC68881UM, 2nd ed., §7.2, §9.8, ch. 10). The control unit owns the
// CIR contents and dialog state; this block only runs bus cycles.
//
// Response and save CIR reads are synchronous: AS, DS and CS are sampled on
// a CLK rise and data and DSACK follow on the second CLK fall (§10.4.1).
// Other cycles answer one clk_sys after the pin condition. cu_hold withholds
// DSACK from asynchronous cycles, cu_hold_op from operand CIR cycles only
// (§10.5). ce and ce_n never fall on the same clk_sys.
module m68881_biu
	import m68881_pkg::*;
#(
	parameter bit SAVESTATE = 1'b1
) (
	input  wire        clk_sys,
	input  wire        ce,
	input  wire        ce_n,
	input  wire        reset,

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

	input  wire [15:0] cu_response,
	input  wire [15:0] cu_save,
	input  wire [15:0] cu_restore,
	input  wire [31:0] cu_operand,
	input  wire [7:0]  cu_regsel,
	input  wire        cu_hold,
	input  wire        cu_hold_op,   // delay operand CIR cycles only
	output wire        ev,
	output wire        ev_write,
	output wire [4:0]  ev_addr,
	output wire [3:0]  ev_lanes,
	output wire [31:0] ev_data,

	input  wire        ss_shift,
	input  wire        ss_si,
	output wire        ss_so,
	output wire        ss_busy
);

	biu_state_t st;

	// Fig. 10-2. Lane [3] is D31-D24. 16-bit CIRs always sit on D31-D16.
	logic [3:0] lanes;
	logic [1:0] dsack;
	always_comb begin
		if (!size_n) begin
			lanes = 4'b1000 >> {a[4] & a[1], a[0]};
			dsack = 2'b01;
		end else if (!a[0]) begin
			lanes = (a[4] && a[1]) ? 4'b0011 : 4'b1100;
			dsack = 2'b10;
		end else begin
			lanes = a[4] ? 4'b1111 : 4'b1100;
			dsack = a[4] ? 2'b11 : 2'b10;
		end
	end

	// Asynchronously readable CIRs, as they appear on a 32-bit bus. Write-only,
	// unimplemented and reserved locations read as ones (§7.2).
	logic [31:0] async_word;
	always_comb begin
		case (a[4:1])
			CIR_RESTORE:          async_word = {cu_restore, 16'hffff};
			CIR_OPERAND, 4'h9:    async_word = cu_operand;
			CIR_REGSEL:           async_word = {cu_regsel, 8'h00, 16'hffff};
			default:              async_word = 32'hffffffff;
		endcase
	end

	wire sync_reg = (a[4:1] == CIR_RESPONSE) || (a[4:1] == CIR_SAVE);
	wire held = cu_hold || (cu_hold_op && a[4:2] == 3'b100);
	wire sync_word_save = (a[4:1] == CIR_SAVE);

	always_ff @(posedge clk_sys) begin
		if (reset) begin
			st <= '0;
		end else if (!(SAVESTATE && ss_shift)) begin
			st.ev  <= 1'b0;
			st.neg <= 1'b0;
			case (st.phase)
				BIU_IDLE: begin
					st.addr  <= a;
					st.lanes <= lanes;
					st.dsack <= dsack;
					if (!cs_n && !as_n && r_w && sync_reg) begin
						if (ce && !ds_n) begin
							st.phase <= BIU_SYNC;
							st.falls <= 1'b0;
							st.data  <= {sync_word_save ? cu_save : cu_response, 16'hffff};
						end
					end else if (!cs_n && !as_n && !ds_n && r_w) begin
						if (!held) begin
							st.phase <= BIU_READ;
							st.drive <= 1'b1;
							st.ack   <= 1'b1;
							st.data  <= async_word;
						end
					end else if (!cs_n && !as_n && !r_w) begin
						if (!ds_n && !held) begin
							st.phase <= BIU_WRITE_DS;
							st.ack   <= 1'b1;
							st.data  <= d_i;
						end else begin
							st.phase <= BIU_WRITE;
						end
					end
				end

				BIU_SYNC: begin
					if (as_n || ds_n) begin
						st.phase <= BIU_IDLE;
					end else if (ce_n) begin
						st.falls <= 1'b1;
						if (st.falls) begin
							st.phase <= BIU_READ;
							st.drive <= 1'b1;
							st.ack   <= 1'b1;
						end
					end
				end

				// Internal actions start when DS rises (§10.5).
				BIU_READ: begin
					if (as_n || ds_n) begin
						st.phase <= biu_phase_t'(ds_n ? BIU_IDLE : BIU_WAIT_DS);
						st.drive    <= 1'b0;
						st.ack      <= 1'b0;
						st.neg      <= 1'b1;
						st.ev       <= ds_n;
						st.ev_write <= 1'b0;
					end
				end

				BIU_WRITE: begin
					if (as_n) begin
						st.phase <= BIU_IDLE;
					end else if (!ds_n && !held) begin
						st.phase <= BIU_WRITE_DS;
						st.ack   <= 1'b1;
						st.data  <= d_i;
					end
				end

				BIU_WRITE_DS: begin
					st.ev_write <= 1'b1;
					if (as_n) begin
						st.phase <= biu_phase_t'(ds_n ? BIU_IDLE : BIU_WAIT_DS);
						st.ack   <= 1'b0;
						st.neg   <= 1'b1;
						st.ev    <= ds_n;
					end else if (ds_n) begin
						st.phase <= BIU_WRITE_AS;
						st.ev    <= 1'b1;
					end else begin
						st.data <= d_i;
					end
				end

				BIU_WRITE_AS: begin
					if (as_n) begin
						st.phase <= BIU_IDLE;
						st.ack   <= 1'b0;
						st.neg   <= 1'b1;
					end
				end

				default: begin
					if (ds_n) begin
						st.phase <= BIU_IDLE;
						st.ev    <= 1'b1;
					end
				end
			endcase
		end
	end

	// DSACK is driven high once before release (§9.8). Pins stay released
	// while the savestate chain shifts through these bits.
	wire shifting = SAVESTATE && ss_shift;

	assign d_o        = st.data;
	assign d_oe       = (st.drive && !shifting) ? st.lanes : 4'b0000;
	assign dsack_n_o  = st.ack ? ~st.dsack : 2'b11;
	assign dsack_n_oe = ((st.ack || st.neg) && !shifting) ? 2'b11 : 2'b00;

	assign ev       = st.ev;
	assign ev_write = st.ev_write;
	assign ev_addr  = st.addr;
	assign ev_lanes = st.lanes;
	assign ev_data  = st.data;

	assign ss_so   = ss_si;
	// Never quiet while the host holds a strobe on the chip, recognized or not.
	assign ss_busy = (st.phase != BIU_IDLE) || st.ev || st.neg || (!cs_n && !as_n);

endmodule
