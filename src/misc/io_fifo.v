//
// io_fifo.v
//
// Atari ST(E) io controller FIFO for the MiST board
// https://github.com/mist-devel/mist-board
//
// Copyright (c) 2013 Till Harbaum <till@harbaum.org> 
//
// This source file is free software: you can redistribute it and/or modify 
// it under the terms of the GNU General Public License as published 
// by the Free Software Foundation, either version 3 of the License, or 
// (at your option) any later version. 
//
// This source file is distributed in the hope that it will be useful,
// but WITHOUT ANY WARRANTY; without even the implied warranty of 
// MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the 
// GNU General Public License for more details.
//
// You should have received a copy of the GNU General Public License 
// along with this program.  If not, see <http://www.gnu.org/licenses/>. 

// TODO: Make this truly async
// http://www.asic-world.com/examples/verilog/asyn_fifo.html

module io_fifo #(
 parameter DATA_WIDTH = 8,
 parameter DEPTH = 4
)(
	input reset,
	
	input [DATA_WIDTH-1:0] in,
	input in_clk,
	input in_strobe,
	input in_enable,
	
	input out_clk,
	output [DATA_WIDTH-1:0] out,
	input out_strobe,
	input out_enable,

	output [DEPTH-1:0] space,
	output empty,
	output [DEPTH-1:0] used,
	output full
);

localparam FIFO_ADDR_BITS = DEPTH;
localparam FIFO_DEPTH = (1 << FIFO_ADDR_BITS);

`ifdef UART_FIFO_BSRAM
reg [DATA_WIDTH-1:0] fifo [FIFO_DEPTH-1:0] /* synthesis syn_ramstyle = "block_ram" */;
`else
reg [DATA_WIDTH-1:0] fifo [FIFO_DEPTH-1:0];
`endif
reg [FIFO_ADDR_BITS-1:0] writeP, readP;

// 1'd1: keep the sum as wide as the pointers, otherwise full is never
// detected for writeP == 4'hf (the unsized 1 makes the sum 32 bit wide)
assign full = (readP == (writeP + 1'd1));
assign empty = (readP == writeP);
assign used = writeP - readP;

assign space = readP - writeP - 1'd1;

// the strobes may not be in the right clock domain, so bring them into the 
// local clock domain
reg in_strobeD, in_strobeD2;
reg out_strobeD, out_strobeD2;

wire push = (in_strobeD && !in_strobeD2) || in_enable;
wire pop = (out_strobeD && !out_strobeD2) || out_enable;

`ifdef UART_FIFO_BSRAM
// The UART uses the same clock for both ports. Prefetch the output for
// the pointers after this edge, including the last value when empty.
wire [FIFO_ADDR_BITS-1:0] next_writeP = reset ? 0 : writeP + push;
wire [FIFO_ADDR_BITS-1:0] next_readP = reset ? 0 : readP + pop;
wire [FIFO_ADDR_BITS-1:0] read_addr =
	(next_readP == next_writeP) ? next_readP - 1'd1 : next_readP;
wire forward_write = !reset && push && (writeP == read_addr);

reg [DATA_WIDTH-1:0] read_data;
reg [DATA_WIDTH-1:0] forwarded_data;
reg forward_write_d;

always @(posedge out_clk) begin
	read_data <= fifo[read_addr];
	// Use the just-written byte when both ports access the same address.
	forward_write_d <= forward_write;
	if(forward_write)
		forwarded_data <= in;
end

assign out = forward_write_d ? forwarded_data : read_data;
`else
// present current value. If fifo is empty show last value
assign out = !empty?fifo[readP]:fifo[readP-1'd1];
`endif

always @(posedge out_clk) begin
	// bring strobes in local clock domain
	out_strobeD <= out_strobe;
	out_strobeD2 <= out_strobeD;
	
	if(reset)
		readP <= 0;
	else begin
		// rising edge on fifo read strobe from io controller
		if(pop)
			readP <= readP + 1'd1;
	end
end

always @(posedge in_clk) begin
	// bring strobes in local clock domain
	in_strobeD <= in_strobe;
	in_strobeD2 <= in_strobeD;
	
	if(reset)
		writeP <= 0;
	else begin
		// rising edge on strobe signal causes write
		// or in_enable being true
		if(push) begin
			fifo[writeP] <= in;
			writeP <= writeP + 1'd1;
		end
	end
end	

endmodule
