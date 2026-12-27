//
// flash_qspi.v - reading the kickstart directly from a W25Q64 and
//                similar spi flash with quad IO reads
//
// Used instead of flash_dspi.v with QSPI_KICKSTART. The kickstart is then
// not copied into the sdram: every cpu read of the rom is answered from the
// flash itself. A read for the cpu cache is a line of four 16 bit words, the
// first word in data[63:48], the last in data[15:0].
//
// The reads use the "Fast Read Quad I/O" command (EBh): address and data
// take four bits per clock on IO0..IO3 (WP and HOLD become IO2 and IO3).
// A read takes, after the 8 clocks of the command on IO0:
//
//   clocks  0..5   address A23..A0, four bits per clock
//           6..7   mode bits M7..M0, all ones: no continuous read mode
//           8..11  dummy clocks
//          12..27  data of the line, four bits per clock
//          28..43  data of the next line, and so on
//
// A line takes 36 clocks, at 85 MHz that's 420 ns from the chip select to
// the last bit. The flash goes on sending the following lines as long as
// the chip select stays low. This is used as a prefetch, as the cpu mostly
// reads the rom one line after the other:
//  - after a line that was asked for, the read goes on with the next one
//  - a line that comes in before anybody asked for it is kept, and the
//    read stops there. Asking for it is answered at once, and the read
//    of the line after it starts.
//  - asking for any other line ends the read and starts a new one at its
//    address
//
// The quad commands need the Quad Enable bit (QE) in status register 2.
// It's set at every start in the volatile copy of the status register
// (50h, then 01h 00h 02h), so the flash's non-volatile settings never change.
// The "Continuous Read Mode", which saves the command, isn't used: it makes
// no difference to the speed, and the flash may not take other commands when
// the FPGA is reconfigured, e.g. to write the flash over USB. A flash still in
// that mode (flash_dspi.v uses it) leaves it in the set up sequence below.
//
// With WORD_READS = 1 the reader serves a plain 68000 without a cache instead:
// it behaves like a rom chip with a fixed access time. Every read is a single
// word and takes the same time wherever it is, so the rom never adds a wait
// state. This works since the 68000 has its address out half a cycle before
// the address strobe, and the flash only needs it after the 8 clocks of the
// command. In clocks from the falling edge of the address strobe:
//
//   -4.5  the address is in the rom: the command starts
//    2.5  if the address strobe isn't low or it's a write, the chip select
//         goes high again. The flash has got 7 of the 8 command bits then
//         and ignores them. All of this repeats with the next 7 MHz cycle.
//    3.5  otherwise the address follows the command
//   21.5  the word is complete and stays until the next read
//   24    the minimig takes it at the earliest (minimig_m68k_bridge.v)
//
// READ_DELAY adds to the 21.5 and must not be more than 1.
//
// A cpu with a cache (WORD_READS = 0) also reads the rom without it, e.g. data
// that isn't cached or everything with the turbo off. These reads are single
// words as well (bus_req), as a line would take too long. The bus cycle is
// that of the 68000, so it has no wait states if the command is sent before
// the address strobe:
//  - bus_req comes with the cpu's request, up to one 7 MHz cycle
//    before the address strobe. It stops a prefetch.
//  - often it comes later than that. So for a while after a word was read a
//    command is sent in every 7 MHz cycle the flash isn't used, at the same
//    time as above. It is dropped as well if nothing is wanted, or goes on
//    with the word or the line that is.
// bus_rdy tells that the word will be there in time if the minimig ends the
// wait states at the second 28 MHz edge from then on or later: it takes the
// word five edges after that.
//
// Clock domains: the requests come from the 28 MHz domain. req toggles
// for each read, addr stays stable until ack follows req. The constraints
// (nanomig_common.sdc) allow signals from the 28 MHz domain three clocks to
// get here, so req is taken in after three flip flops, when addr has
// arrived for sure. data and ack only change on the last clk edge before a
// rising edge of the 28 MHz clock, which comes half a clock later (its edges
// are at falling edges of clk). These edges are found with the sync input
// (clk7_en), like the sdram controller does. The constraints for both are
// in nanomig_qspi_kick.sdc, those for WORD_READS in nanomig_qspi_kick68k.sdc.
// bus_req is taken in half a clock after it changed and bus_rdy changes like
// ack. bus_data has the 1.5 clocks nanomig_common.sdc allows at least.

module flash_qspi
(
 input             clk,        // 85 MHz, the flash clock (phase shifted at the pin)
 input             resetn,
 input             sync,       // clk7_en of the 28 MHz domain
 output            ready,      // the flash is set up for quad reads

 input             req,        // toggles to request a read
 input      [22:2] addr,       // line address (a line is four 16 bit words)
 output reg [63:0] data,       // the line, first word in [63:48]
 output reg        ack,        // follows req once data is valid

 // WORD_READS = 1, instead of the four above: the 68000 bus
 input             bus_sel,    // the address is in the rom
 input             bus_as_n,   // address strobe
 input             bus_rw,     // high for reads
 input      [22:0] bus_addr,   // word address
 output     [15:0] bus_data,
 // WORD_READS = 0, words that don't go through the cache: bus_addr, bus_data and
 input             bus_req,    // high while a word is wanted, low for a 28 MHz clock in between
 output reg        bus_rdy,    // the word will be there in time

 // interface to the chip
 output            mspi_cs,
 inout             mspi_di,    // IO0, data in into the flash in spi mode
 inout             mspi_do,    // IO1, data out from the flash in spi mode
 inout             mspi_wp,    // IO2
 inout             mspi_hold   // IO3
`ifdef VERILATOR
 ,input      [3:0] mspi_din    // { IO3, IO2, IO1, IO0 }
`endif
);

parameter READ_DELAY = 0;      // extra clocks before the first data bit is sampled
parameter WORD_READS = 0;      // 1: single words for a 68000 instead of lines for a cache

// ---------------------------------------------------------------------------
// set up after reset, each part in its own chip select, sent on IO0 in
// plain spi mode while IO2 and IO3 are kept high (WP and HOLD inactive):
//   - 8 and then 16 ones: a flash still in a continuous read mode (e.g.
//     from before a reconfiguration of the FPGA) sees mode bits with M4 = 1
//     and leaves that mode
//   - 50h: write enable for the volatile status register
//   - 01h 00h 02h: write status registers 1 and 2 with QE = 1, no protected
//     blocks. The W25Q64FV doesn't have 31h, which writes register 2 alone.
// The flash wants the chip select high for 50 ns after 50h.
// init counts down, the steps are at these counts:

localparam [6:0] INIT_START = 7'd106;

wire init_cs_low  = init == 7'd106 || init == 7'd94 || init == 7'd70 || init == 7'd56;
wire init_cs_high = init == 7'd98 || init == 7'd78 || init == 7'd62 || init == 7'd32;

localparam [7:0]  CMD_WEVSR  = 8'h50;     // write enable for the volatile status register
localparam [23:0] CMD_WSRQE  = 24'h010002; // write status registers 1, 2: QE = 1

reg [6:0] init;
wire [6:0]  init_b1 = init - 7'd62;
wire [6:0]  init_b2 = init - 7'd32;
wire init_io0 = (init >= 7'd62 && init <= 7'd69) ? CMD_WEVSR[init_b1[2:0]] :
                (init >= 7'd32 && init <= 7'd55) ? CMD_WSRQE[init_b2[4:0]] :
                1'b1;

assign ready = (init == 7'd0);

// ---------------------------------------------------------------------------
// the reads

localparam [7:0] CMD_RD_QIO = 8'heb;  // "Fast Read Quad I/O"

// t counts the clocks of a read from the address on. The command comes before
// it: t starts at T_CMD and wraps to 0. While the read goes on with the next
// line, t goes back to T_FIRST. The pins go out one clock late (pin_*) and the
// data comes in one clock late (io_r).
localparam [5:0] T_CMD   = 6'd56;   // 56..63: the command, MSB first on IO0
localparam [5:0] T_MODE  = 6'd6;
localparam [5:0] T_DUMMY = 6'd8;
localparam [5:0] T_DATA  = 6'd12;
localparam [5:0] T_FIRST = T_DATA + 6'd2 + READ_DELAY;     // the first data in io_r
localparam [5:0] T_LAST  = T_FIRST + 6'd15;                // the last one of a line

localparam [5:0] T_LASTW = T_FIRST + 6'd3;                 // the last one of a single word

reg        busy;            // the flash is selected for a read
reg  [5:0] t;
reg [22:2] line;            // the line read (coming in)
reg [22:2] line_next;       // the one after it, a clock after line changes
reg  [1:0] word;            // the word of the line it begins with, 0 unless WORD_READS
reg        asked;           // line has been asked for
reg [59:0] shift;           // the data of line comes in here
reg [63:0] line_in;         // the line that came in last ...
reg        held;            // ... nobody has asked for yet (the read stopped)
reg        next;            // start a read of the next line (after a held one was taken)
reg        word_rd;         // the read is a single word (or nothing yet) for bus_req
reg  [1:0] cs_high;         // clocks the chip select has been high, up to three

wire in_cmd  = t >= T_CMD;
wire in_addr = t < T_MODE;

// address and mode bits, four per clock
wire [23:0] byte_addr = word_rd ? { bus_addr, 1'b0 } : { line, word, 1'b0 };
wire [2:0]  nibble = t[2:0];
wire [3:0]  addr_out = (nibble == 3'd0) ? byte_addr[23:20] :
                       (nibble == 3'd1) ? byte_addr[19:16] :
                       (nibble == 3'd2) ? byte_addr[15:12] :
                       (nibble == 3'd3) ? byte_addr[11:8] :
                       (nibble == 3'd4) ? byte_addr[7:4] :
                                          byte_addr[3:0];

// what the pins do: spi mode (init, command) drives IO0 and keeps IO2/IO3
// high, the address and mode phase drives all four, the flash drives them
// after. After a read they are released for one more clock: the flash may
// still drive them shortly after the chip select went high.
wire spi_mode = !ready || (busy && in_cmd);
wire [3:0] io_oe  = spi_mode ? 4'b1101 :
                    (busy && t < T_DUMMY) ? 4'b1111 :
                    (busy || cs_high == 2'd0) ? 4'b0000 : 4'b1101;
wire [3:0] io_out = !ready ? { 2'b11, 1'b0, init_io0 } :
                    (busy && in_cmd) ? { 2'b11, 1'b0, CMD_RD_QIO[3'd7 - t[2:0]] } :
                    (busy && in_addr) ? addr_out :
                    4'b1111;

reg mspi_cs_i;

// The pins are driven straight from registers, one clock later. The flash
// clock is shifted against clk (see nanomig_common.sdc): logic between
// the registers and the pins could make them too late for the flash,
// depending on the placement. All pins are off (tri-stated) in reset.
reg [3:0] pin_out, pin_oe;
reg       pin_cs, pin_cs_oe;

always @(posedge clk or negedge resetn) begin
   if(!resetn) begin
      pin_out   <= 4'b1111;
      pin_oe    <= 4'b0000;
      pin_cs    <= 1'b1;
      pin_cs_oe <= 1'b0;
   end else begin
      pin_out   <= io_out;
      pin_oe    <= io_oe;
      pin_cs    <= mspi_cs_i;
      pin_cs_oe <= 1'b1;
   end
end

assign mspi_cs   = pin_cs_oe ? pin_cs : 1'bz;
assign mspi_di   = pin_oe[0] ? pin_out[0] : 1'bz;
assign mspi_do   = pin_oe[1] ? pin_out[1] : 1'bz;
assign mspi_wp   = pin_oe[2] ? pin_out[2] : 1'bz;
assign mspi_hold = pin_oe[3] ? pin_out[3] : 1'bz;

`ifdef VERILATOR
wire [3:0] io_in = mspi_din;
`else
wire [3:0] io_in = { mspi_hold, mspi_wp, mspi_do, mspi_di };
`endif

// The pins are sampled by a register of their own, which is placed in the
// IO cells and so samples at the same point in every build. Any other
// logic at the pins would move it into the fabric, up to 3 ns further away
// depending on the placement, and the reads would lose their margin.
reg [3:0] io_r;
always @(posedge clk) io_r <= io_in;

// ---------------------------------------------------------------------------
// the phase of the 28 MHz clock: clk7_en rises at one of its edges and is
// seen in sync_d at the next clk edge, half a clock later. edge28 is high in
// the clocks that end at the last clk edge before a 28 MHz edge.

reg       sync_d, sync_d2;
reg [1:0] ph28;
wire      edge28 = (ph28 == 2'd0);

// Single words: the reads are locked to the 7 MHz cycles, cyc counts their 12
// clocks. The falling edge of the address strobe comes half a clock after
// it became 10.
// The address strobe is always high for more than one 7 MHz cycle between two
// bus cycles. The first one can't be followed by a new address strobe yet, so
// no command is sent in it.
reg [3:0] cyc;
reg       bus_idle;         // the address strobe was high one 7 MHz cycle ago
wire      bus_slot  = (cyc == 4'd5);
wire      bus_start = bus_slot && bus_sel && bus_as_n && bus_idle;

// the word stays in the shift register until the next read
assign    bus_data  = shift[15:0];

// a request is taken in four clocks after it toggled, when addr has
// arrived as well
reg [2:0] req_s;
reg       req_seen;         // the last request taken
reg       done;             // line_in is the answer, it waits for edge28
wire      pending = (req_s[2] != req_seen) && !done;

// a read starts once the chip select has been high for a while (four clocks
// at the pin, the flash needs 10 ns)
wire      start = !busy && cs_high == 2'd3;
// the line coming in is wanted: asked for before, or right now
wire      wanted = asked || (pending && line == addr);

// WORD_READS = 0: the single words
reg       bus_req_s;
reg       bus_ans;          // the flash has been given the address for this bus_req
reg [4:0] bus_recent;       // counts down the 7 MHz cycles after a word was read
wire      bus_want  = bus_req_s && !bus_ans;
wire      bus_guess = bus_slot && bus_recent != 5'd0 && !bus_req_s;

always @(posedge clk or negedge resetn) begin
   if(!resetn) begin
      init      <= INIT_START;
      mspi_cs_i <= 1'b1;
      busy      <= 1'b0;
      t         <= 6'd0;
      asked     <= 1'b0;
      held      <= 1'b0;
      next      <= 1'b0;
      cs_high   <= 2'd0;
      req_s     <= 3'b000;
      req_seen  <= 1'b0;
      done      <= 1'b0;
      ack       <= 1'b0;
      sync_d    <= 1'b0;
      sync_d2   <= 1'b0;
      ph28      <= 2'd0;
      cyc       <= 4'd0;
      bus_idle  <= 1'b0;
      line      <= 21'd0;
      word      <= 2'd0;
      word_rd   <= 1'b0;
      bus_ans   <= 1'b0;
      bus_rdy   <= 1'b0;
      bus_req_s <= 1'b0;
      bus_recent <= 5'd0;
      line_next <= 21'd0;
      shift     <= 60'd0;
      line_in   <= 64'd0;
      data      <= 64'd0;
   end else begin
      sync_d  <= sync;
      sync_d2 <= sync_d;
      ph28    <= (sync_d && !sync_d2) ? 2'd0 : (ph28 == 2'd2) ? 2'd0 : ph28 + 2'd1;

      cyc <= (sync_d && !sync_d2) ? 4'd0 : cyc + 4'd1;
      if(WORD_READS) begin
         if(bus_slot) bus_idle <= bus_as_n;
      end else begin
         bus_req_s <= bus_req;   // half a clock after it changed
         if(!bus_req_s) bus_ans <= 1'b0;
         // 18 clocks from the address to the complete word
         if(edge28) bus_rdy <= bus_req_s && bus_ans && !(busy && in_cmd);
         if(bus_ans)
            bus_recent <= 5'd31;
         else if(bus_slot && bus_recent != 5'd0)
            bus_recent <= bus_recent - 5'd1;
      end

      req_s   <= { req_s[1:0], req };
      line_next <= line + 21'd1;   // (line stays for longer than that)
      cs_high <= !mspi_cs_i ? 2'd0 : (cs_high == 2'd3) ? 2'd3 : cs_high + 2'd1;

      // Where the request handling below and the end of a line in the
      // read further down set the same register in one clock, the latter
      // counts (e.g. asked at the end of a line).
      if(!ready) begin
         // the set up sequence
         if(init_cs_low)  mspi_cs_i <= 1'b0;
         if(init_cs_high) mspi_cs_i <= 1'b1;
         init <= init - 7'd1;
      end else if(WORD_READS) begin
         if(bus_start && start) begin
            // send the command, there's no address needed yet
            busy      <= 1'b1;
            mspi_cs_i <= 1'b0;
            t         <= T_CMD;
         end else if(busy && t == 6'd62 && (bus_as_n || !bus_rw)) begin
            // the 68000 doesn't read the rom now
            busy      <= 1'b0;
            mspi_cs_i <= 1'b1;
         end
         if(t == 6'd63)
            { line, word } <= bus_addr;
      end else if(busy && word_rd) begin
         // a single word: the command is the same for everything, so what
         // is read has to be known only now
         if(t == 6'd62) begin
            if(bus_want)
               bus_ans <= 1'b1;
            else if(pending && !(held && line == addr)) begin
               // a line is wanted instead
               req_seen <= req_s[2];
               line     <= addr;
               asked    <= 1'b1;
               held     <= 1'b0;
               next     <= 1'b0;
               word_rd  <= 1'b0;
            end else begin
               // the flash has got 7 of the 8 command bits, it ignores them
               busy      <= 1'b0;
               mspi_cs_i <= 1'b1;
            end
         end
      end else if(bus_want && !(busy && asked)) begin
         if(busy) begin
            // stop reading ahead
            busy      <= 1'b0;
            mspi_cs_i <= 1'b1;
         end else if(start) begin
            busy      <= 1'b1;
            word_rd   <= 1'b1;
            mspi_cs_i <= 1'b0;
            t         <= T_CMD;
         end
         next <= 1'b0;
      end else if(pending) begin
         if(held && line == addr) begin
            // the line is here already, answer it and read the one after it
            req_seen <= req_s[2];
            done     <= 1'b1;
            held     <= 1'b0;
            next     <= 1'b1;
            line     <= line_next;
         end else if(busy && line == addr) begin
            // it's the line coming in
            req_seen <= req_s[2];
            asked    <= 1'b1;
         end else if(busy) begin
            // some other line is coming in, stop
            busy      <= 1'b0;
            mspi_cs_i <= 1'b1;
         end else if(start) begin
            // read it
            req_seen  <= req_s[2];
            line      <= addr;
            asked     <= 1'b1;
            held      <= 1'b0;
            next      <= 1'b0;
            busy      <= 1'b1;
            word_rd   <= 1'b0;
            mspi_cs_i <= 1'b0;
            t         <= T_CMD;
         end
      end else if(next && start && !bus_ans) begin
         // read the line after the one taken, nobody has asked for it yet
         asked     <= 1'b0;
         next      <= 1'b0;
         busy      <= 1'b1;
         word_rd   <= 1'b0;
         mspi_cs_i <= 1'b0;
         t         <= T_CMD;
      end else if(bus_guess && start) begin
         // a word may be asked for in time for this command
         busy      <= 1'b1;
         word_rd   <= 1'b1;
         mspi_cs_i <= 1'b0;
         t         <= T_CMD;
      end

      if(busy) begin
         t <= t + 6'd1;     // wraps from the command (56..63) to the address (0)
         if(t >= T_FIRST && !in_cmd)
            shift <= { shift[55:0], io_r };
         if(WORD_READS || word_rd) begin
            if(t == T_LASTW) begin
               busy      <= 1'b0;
               mspi_cs_i <= 1'b1;
            end
         end else if(t == T_LAST) begin
            // a line is complete
            line_in <= { shift, io_r };
            if(wanted) begin
               // answer it and go on with the next line
               done  <= 1'b1;
               asked <= 1'b0;
               line  <= line_next;
               t     <= T_FIRST;
            end else begin
               // keep it until it's asked for, stop
               held      <= 1'b1;
               busy      <= 1'b0;
               mspi_cs_i <= 1'b1;
            end
         end
      end

      // the answer, at an edge of the 28 MHz clock
      if(done && edge28) begin
         data <= line_in;
         ack  <= req_seen;
         done <= 1'b0;
      end
   end
end

endmodule
