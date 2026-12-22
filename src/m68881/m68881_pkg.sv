// Shared types and constants for the MC68881 chip.
package m68881_pkg;

	// CIR word offsets, A4-A1 (MC68881UM, 2nd ed., Table 7-2).
	localparam logic [3:0] CIR_RESPONSE  = 4'h0;
	localparam logic [3:0] CIR_CONTROL   = 4'h1;
	localparam logic [3:0] CIR_SAVE      = 4'h2;
	localparam logic [3:0] CIR_RESTORE   = 4'h3;
	/* verilator lint_off UNUSEDPARAM */
	localparam logic [3:0] CIR_OPWORD    = 4'h4;
	/* verilator lint_on UNUSEDPARAM */
	localparam logic [3:0] CIR_COMMAND   = 4'h5;
	localparam logic [3:0] CIR_CONDITION = 4'h7;
	localparam logic [3:0] CIR_OPERAND   = 4'h8; // and 4'h9
	localparam logic [3:0] CIR_REGSEL    = 4'ha;

	// Idle null primitive (Table 7-3). FSAVE format words (p. 4-87); FRESTORE
	// accepts any $00xx as null (Table 6-6).
	localparam logic [15:0] PRIM_NULL_IDLE = 16'h0802;
	localparam logic [15:0] FMT_NULL       = 16'h0018;
	localparam logic [15:0] FMT_NOT_READY  = 16'h0118;
	localparam logic [15:0] FMT_ILLEGAL    = 16'h0218;

	// Exception vectors (Table 7-7).
	localparam logic [7:0] VEC_FLINE = 8'h0b;
	localparam logic [7:0] VEC_PROTO = 8'h0d;
	localparam logic [7:0] VEC_BSUN  = 8'h30;

	typedef enum logic [3:0] {
		CU_IDLE,
		CU_CMD,    // first primitive posted, waiting for its read
		CU_WAIT,   // received while the APU is busy
		CU_XIN,    // operand CIR writes expected
		CU_XOUT,   // operand CIR reads expected
		CU_RUN,    // APU finishing; $0900 until it stops
		CU_CONV,   // store conversion running
		CU_EAOUT,  // outbound EA primitive posted
		CU_FMM,    // transfer multiple primitive posted
		CU_COND,   // condition waiting for the APU
		CU_EXC     // exception primitive posted
	} cu_phase_t;

	// What an operand transfer feeds or drains.
	typedef enum logic [2:0] {
		SINK_APU,  // operand longwords to or from the APU
		SINK_KFAC, // dynamic k-factor register, then conversion
		SINK_MASK, // dynamic FMOVEM register list
		SINK_CREG, // FPCR, FPSR, FPIAR
		SINK_FRAME // state frame
	} cu_sink_t;

	typedef struct packed {
		cu_phase_t   phase;
		cu_sink_t    sink;
		logic        null_st;  // nothing executed since reset or null restore
		logic [15:0] resp;
		logic [15:0] cmd;      // command/condition register
		logic        pend;     // command or predicate received, not begun
		logic        cond;     // the pending word is a predicate
		logic [31:0] opr;      // operand register
		logic [3:0]  vb;       // operand bytes written or read in this longword
		logic        full;     // operand register holds a whole longword
		logic [1:0]  fage;     // CLK edges the full operand register has waited
		logic [7:0]  left;     // bytes still to move through the operand CIR
		logic [2:0]  creg;     // control registers left: FPCR, FPSR, FPIAR
		logic        regsel;   // register select read expected
		logic [7:0]  mask;
		logic [15:0] fpcr;
		logic [31:0] fpsr;
		logic [31:0] fpiar;
		logic        exc;      // EXC PEND
		logic        pv;       // protocol violation pending
		logic [2:0]  frame;    // state frame longword index
		logic [31:0] sopr;     // operand register image for the frame
		logic [31:0] sflags;   // frame word holding the BIU flags
		logic        fbusy;    // the frame being moved is a busy frame
		logic        sreq;     // FSAVE waits for the APU's next checkpoint
		logic        rreq;     // start the APU's restore after the abort
		logic [2:0][31:0] obuf; // store result, first longword in [0]
		logic [1:0]  ocnt;     // store longwords buffered
		logic        onext;    // obuf[0] follows the operand register out
		logic [15:0] restore;  // restore CIR read value
		logic [7:0]  hi;       // high byte of a 16-bit CIR written on its own
		logic        start;    // one-clock pulses to the APU
		logic        kill;
		logic        apu_rst;
		logic        take;     // took an APU output longword
	} cu_state_t;

	localparam int CU_SS_BITS = $bits(cu_state_t);

	typedef enum logic [2:0] {
		BIU_IDLE,
		BIU_SYNC,     // sampled, waiting for the second CLK fall
		BIU_READ,     // data and DSACK driven until AS or DS rises
		BIU_WRITE,    // write seen, waiting for DS
		BIU_WRITE_DS, // acknowledged, latching while DS is low
		BIU_WRITE_AS, // DS rose, holding DSACK until AS rises
		BIU_WAIT_DS   // AS ended the cycle first, event waits for DS
	} biu_phase_t;

	typedef struct packed {
		biu_phase_t  phase;
		logic        falls;   // CLK falls seen since the sync sample
		logic [4:0]  addr;    // A4-A0 at cycle start
		logic [3:0]  lanes;   // active byte lanes, [3] = D31-D24
		logic [1:0]  dsack;   // asserted DSACK1, DSACK0 for this cycle
		logic        drive;   // read data on the bus
		logic        ack;     // DSACK driven with the size encoding
		logic        neg;     // DSACK driven high for one clock after a cycle
		logic [31:0] data;    // read data, or write data latched from D
		logic        ev;      // one-clock access event to the control unit
		logic        ev_write;
	} biu_state_t;



	// Microsequencer return stack. The call graph needs four live entries;
	// busy-frame replays need six.
	localparam int SEQ_DEPTH = 8;
	localparam int SEQ_SPW   = $clog2(SEQ_DEPTH + 1);

	// Branch choice supplied by the condition logic for the current word.
	typedef enum logic [1:0] {
		EDGE_A9,
		EDGE_A14,
		EDGE_B15,
		EDGE_B10
	} seq_edge_t;

	typedef struct packed {
		logic                      run;
		logic                      half;    // first CLK of the two-CLK microcycle seen
		logic                      fetched; // ROM outputs match pc
		logic [9:0]                pc;
		logic [SEQ_SPW-1:0]        sp;
		logic [SEQ_DEPTH-1:0][9:0] ret;
		logic [7:0]                k;       // KCNTR; loops count it to 64
		logic                      err;     // stack overflow or underflow seen
		logic                      done;    // one clock at the end of a routine
		logic                      step;    // one clock as a word retires
	} seq_state_t;

	// Savestates are taken only while the chip is quiet (ss_busy low): the
	// APU idle and no bus cycle open. Then only the CU, FP0-FP7 and T3 (the
	// exceptional operand of the idle frame) carry anything forward.
	// FP0-FP7 are saved through their RAM port (ss_ram), not the chain.
	localparam int SS_T3       = 1 + 67 + 67;
	localparam int EU_SS_BITS  = SS_T3;
	localparam int APU_SS_BITS = EU_SS_BITS;

	// Chip chain order: CU, then the EU. For the board's savestate engine.
	/* verilator lint_off UNUSEDPARAM */
	localparam int CHIP_SS_BITS = CU_SS_BITS + APU_SS_BITS;
	/* verilator lint_on UNUSEDPARAM */

endpackage
