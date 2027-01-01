//
// flash_dspi.v - reading W25Q64FV and similar, 64/128MBit spi flash
//
// This module runs a SPI flash in DSPI/IO mode. In this mode the
// flash uses 2 bit IO for address and data. A full random 16 bit
// read cycle takes 32 clocks in this mode. Furthermore the
// “Continuous Read Mode” is being enabled in the first read which
// allows one 16 bit read in 24 cycles.
//
// At 80MHz this results in a random access time of 300 ns. At
// 100 Mhz, it would be 240ns and at the max allowed 104MHz it
// would be 230ns

module flash
(
 input		   clk,
 input		   resetn,
 output		   ready, 

 // chipset read interface
 input [22:0]	   address, // 16 bit word address
 input		   cs, 
 output reg [15:0] dout,
 
 // interface to the chip
 output			mspi_cs,
 inout			mspi_di, // data in into flash chip
 inout			mspi_hold,
 inout			mspi_wp,
 inout			mspi_do, // data out from flash chip
 
`ifdef VERILATOR		
 input [1:0]	   mspi_din, 
`endif
 
 output reg	   busy
);

parameter	   READ_DELAY = 0;   
// 1: chip select and data come straight from registers, which are placed in
// the IO cells of the pins, and so have the same timing in every build. The
// pins and the read data are one clock later then.
parameter	   PIN_REG = 0;
localparam	   T_READ = 24 + READ_DELAY + PIN_REG;  // state of the first data bits
	  
reg [5:0]	   state;
reg [4:0]          init;

reg		   dspi_mode;
wire [1:0]	   dspi_out;

reg mspi_cs_i = 1'b1;
// drive hold and wp to their static default
assign mspi_hold = !resetn?1'bz:1'b1;
assign mspi_wp   = !resetn?1'bz:1'b1;

wire [1:0] output_en = { 
    dspi_mode?(state<=6'd22):1'b0,    // io1 is do in SPI mode and thus never driven
    dspi_mode?(state<=6'd22):1'b1     // io0 is di in SPI mode and thus always driven
};
      
// use "fast read dual IO" command
wire [7:0]   CMD_RD_DIO = 8'hbb;  

// send 16 1's during init on IO0 to make sure M4 = 1 and dspi is left
wire spi_di = (init>1)?1'b1:CMD_RD_DIO[3'd7-state[2:0]];  // the command is sent in spi mode
   
wire [1:0] data_out = {
    dspi_mode?dspi_out[1]:1'bx,      // never driven in SPI mode
    dspi_mode?dspi_out[0]:spi_di       
};

generate
  if (PIN_REG) begin : pins
    reg       pin_cs, pin_cs_oe;
    reg [1:0] pin_out, pin_oe;

    always @(posedge clk or negedge resetn) begin
      if(!resetn) begin
        pin_cs    <= 1'b1;
        pin_cs_oe <= 1'b0;
        pin_out   <= 2'b11;
        pin_oe    <= 2'b00;
      end else begin
        pin_cs    <= mspi_cs_i;
        pin_cs_oe <= 1'b1;
        pin_out   <= data_out;
        pin_oe    <= output_en;
      end
    end

    assign mspi_cs = pin_cs_oe?pin_cs:1'bz;
    assign mspi_do = pin_oe[1]?pin_out[1]:1'bz;
    assign mspi_di = pin_oe[0]?pin_out[0]:1'bz;
  end else begin : pins
    assign mspi_cs = !resetn?1'bz:mspi_cs_i;
    assign mspi_do = !resetn?1'bz:output_en[1]?data_out[1]:1'bz;
    assign mspi_di = !resetn?1'bz:output_en[0]?data_out[0]:1'bz;
  end
endgenerate

// M(5:4) = 1,0 -> “Continuous Read Mode”
wire [7:0] M = 8'b0010_0000;
     
// flash is ready when init phase has ended
assign ready = (init == 5'd0);  
   
assign dspi_out = (state== 6'd8)?address[22:21]:
		  (state== 6'd9)?address[20:19]:
		  (state==6'd10)?address[18:17]:
		  (state==6'd11)?address[16:15]:
		  (state==6'd12)?address[14:13]:
		  (state==6'd13)?address[12:11]:
		  (state==6'd14)?address[10:9]:
		  (state==6'd15)?address[8:7]:
		  (state==6'd16)?address[6:5]:
		  (state==6'd17)?address[4:3]:
		  (state==6'd18)?address[2:1]:
		  (state==6'd19)?{address[0],1'b0}:
		  (state==6'd20)?M[7:6]:
		  (state==6'd21)?M[5:4]:
		  (state==6'd22)?M[3:2]:
		  (state==6'd23)?M[1:0]:
		  2'bzz;   
   
`ifdef VERILATOR
wire [1:0] dspi_in = mspi_din;  
`else
wire [1:0] dspi_in = { mspi_do, mspi_di };  
`endif
   
always @(posedge clk or negedge resetn) begin
   reg csD, csD2;
   
   if(!resetn) begin
      // initially assume regular spi mode
      dspi_mode <= 1'b0;
      mspi_cs_i <= 1'b1;
      busy <= 1'b0;
      init <= 5'd20;
      csD <= 1'b0;
   end else begin
      csD <= cs;     // bring cs into local clock domain
      csD2 <= csD;   // delay to detect rising edge

      // send 16 1's on IO0 to make sure M4 = 1 and dspi is left and we are in a known state
      if(init != 5'd0) begin
        if(init == 5'd20) mspi_cs_i <= 1'b0;  // select flash chip at begin of 16 1's	 
        if(init == 5'd4)  mspi_cs_i <= 1'b1;  // de-select flash chip at end of 16 1's
	 
        if(init != 5'd1 || !busy)
            init <= init - 5'd1;
      end
	 
      // wait for rising edge of cs or end of init phase
      else if((csD && !csD2 && !busy)||(init == 5'd2)) begin
        mspi_cs_i <= 1'b0;	  // select flash chip	 
        busy <= 1'b1;

        // skip sending command if already in DSPI mode and M(5:4) == (1:0) sent
        if(dspi_mode) state <= 6'd8;
        else	      state <= 6'd0;
      end 

      // run state machine
      if(busy) begin
        state <= state + 6'd1;

        // enter dspi mode after command has been sent
        if(state == 6'd7)
            dspi_mode <= 1'b1;

        // latch output and shift into 16 bit register
	if(state >= T_READ && state <= T_READ+7)
	  dout <= { dout[13:0], dspi_in};

        // signal that the transfer is done
        if(state == T_READ+7) begin
            state <= 6'd0;	    
            busy <= 1'b0;
            mspi_cs_i <= 1'b1;	// deselect flash chip	 
        end
      end
   end
end
   
endmodule
