module sdr16(input clk, inout [15:0] dq, input [12:0] addr, input [1:0] dqm, ba, input cs_n, ras_n, cas_n, we_n);
 reg [15:0] mem [0:(1<<24)-1] /*verilator public_flat_rw*/;
 reg [12:0] row [0:3]; reg [3:0] blen; reg v0,v1; reg [15:0] d0,d1; reg [3:0] bleft; reg [1:0] bidx; reg [23:0] base;
 wire [23:0] ca={ba,row[ba],addr[8:0]};
 always @(posedge clk) begin v1<=v0;d1<=d0;v0<=0;
  if(bleft!=0) begin d0<=mem[{base[23:2],base[1:0]+bidx}];v0<=1;bidx<=bidx+1;bleft<=bleft-1;end
  if(!cs_n) case({ras_n,cas_n,we_n})
   3'b000: blen<=4'd1<<addr[2:0];
   3'b011: row[ba]<=addr;
   3'b101: begin d0<=mem[ca];v0<=1;base<=ca;bidx<=1;bleft<=blen-1;end
   3'b100: begin if(!dqm[1])mem[ca][15:8]<=dq[15:8]; if(!dqm[0])mem[ca][7:0]<=dq[7:0];bleft<=0;end
   default:; endcase end
 assign dq=v1?d1:16'hzzzz;
endmodule
module tb(input clk85, input clk28, input reset, input por, input rst_n, input [2:0] turbo, input cpu32, input [1:0] fast, input [1:0] cpu, output ready);
 wire clk7_en; wire [23:1] ra; wire [15:0] rd,rq; wire bhe,ble,we_n,oe_n,refr; wire [47:0] c48;
`ifdef ENABLE_Z3_32MB
 localparam W=24;
`else
 localparam W=23;
`endif
 wire fsel,flds,fuds,fwr,frdy; wire [W:1] fa; wire [15:0] fdi,fdo; wire [47:0] fd48;
 nanomig nanomig(.clk_sys(clk28),.reset(reset),.por(por),.clk7_en(clk7_en),.memory_config(8'b00001111),.fastram_config({1'b0,fast}),.cpu_config(cpu),.chipset_config(6'b001100),
`ifdef ENABLE_Z3
  .cpu32(cpu32),
`endif
  .floppy_config(4'd0),.video_config(4'd0),
`ifdef ENABLE_TURBO
  .turbo_config(turbo),
`endif
  .ide_config(6'b100000),.mouse_buttons(3'd0),.kbd_mouse_level(1'b0),.kbd_mouse_type(2'd0),.kbd_mouse_data(8'd0),.joystick0(8'd0),.joystick1(8'd0),.uart_rx(1'b1),
  .sdc_img_mounted(8'd0),.sdc_img_size(64'd0),.sdc_busy(1'b0),.sdc_done(1'b0),.sdc_byte_in_strobe(1'b0),.sdc_byte_addr(9'd0),.sdc_byte_in_data(8'd0),
  .ram_data(rd),.ramdata_in(rq),.chip48(c48),.ram_address(ra),._ram_bhe(bhe),._ram_ble(ble),._ram_we(we_n),._ram_oe(oe_n),.refresh(refr),
  .fastram_sel(fsel),.fastram_addr(fa),.fastram_lds(flds),.fastram_uds(fuds),.fastram_dout(fdo),.fastram_dout48(fd48),.fastram_din(fdi),.fastram_wr(fwr),.fastram_ready(frdy));
 wire [15:0] dq; wire [12:0] a; wire [1:0] dqm,ba; wire cs,we,ras,cas,cke;
 sdram #(.SYNC_DELAY(2),.P2_ADDR_WIDTH(W),.CHIP48_BURST(1)) sdram(.sd_data(dq),.sd_addr(a),.sd_dqm(dqm),.sd_ba(ba),.sd_cs(cs),.sd_we(we),.sd_ras(ras),.sd_cas(cas),.sd_cke(cke),
  .clk(clk85),.reset_n(rst_n),.ready(ready),.sync(clk7_en),.refresh(refr),.din(rd),.dout(rq),.dout48(c48),.addr(ra[22:1]),.ds({bhe,ble}),
  .cs(!oe_n|!we_n),.we(!we_n && ra[22:19]!=4'hf),.p2_din(fdi),.p2_dout(fdo),.p2_dout48(fd48),.p2_addr(fa),.p2_ds({fuds,flds}),.p2_cs(fsel),.p2_we(fwr),.p2_ack(frdy));
 sdr16 chip(.clk(clk85),.dq(dq),.addr(a),.dqm(dqm),.ba(ba),.cs_n(cs),.ras_n(ras),.cas_n(cas),.we_n(we));
endmodule
