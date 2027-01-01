// top.sv - Minimig on tang nano 20k toplevel

// =========================================================================
// To use Kick Switch Lite, the ROMs must be flashed like this:
//
// 0x400000 Kickstart 3.1 / 512k (default)
// 0x700000 Kickstart 1.3 / 256k 
// 0x740000 Kickstart 1.3 / 256k 
// 0x780000 Kickstart 3.2 / 512k 
//
// for example: openFPGALoader --external-flash -o 0x400000 kick31.rom
//
// Warning: These addresses are for most common boards. E.g. mega138kpro uses
// 0x600000 for the default kickstart
//
// =========================================================================

// TODO:
// - combine shared HDMI and PA audio scaling and clock into one
// - move pmod handling into seperate file

module top(
  input								 clk,

`ifdef RESET_N
  input								 reset_n,		// button S2
`else
  input								 reset,
`endif

  // buttons
`ifdef USER_N
  input								 user_n,		// button S1
`else
  input								 user,
`endif

`ifdef LEDS_N
  output [`LEDS-1:0]				 leds_n,
`else
  output [`LEDS-1:0]				 leds,
`endif
		   
  output							 ws2812,

  // spi flash interface
  output							 mspi_cs,
  output							 mspi_clk,
  inout								 mspi_di,
  inout								 mspi_hold,
  inout								 mspi_wp,
  inout								 mspi_do,

  // "Magic" port names that the gowin compiler connects to the on-chip SDRAM
  output							 O_sdram_clk,
`ifdef SDRAM_CKE
  output							 O_sdram_cke,
`endif
  output							 O_sdram_cs_n,	// chip select
  output							 O_sdram_cas_n,	// columns address select
  output							 O_sdram_ras_n,	// row address select
  output							 O_sdram_wen_n,	// write enable
  inout [`SDRAM_DATA_WIDTH-1:0]		 IO_sdram_dq,	// 32 bit bidirectional data bus
  output [`SDRAM_RAS_WIDTH-1:0]		 O_sdram_addr,	// 11 bit multiplexed address bus
  output [1:0]						 O_sdram_ba,	// two banks
  output [(`SDRAM_DATA_WIDTH/8)-1:0] O_sdram_dqm,	// 32/4

`ifdef ENABLE_JTAGSELN
  // some boards need to control the jtagseln signal to re-enable JTAG
  output							 jtagseln,
  input								 bl616_jtagsel, 
`endif
		   
`ifdef ENABLE_DB9A
  // generic IO, used for mouse & joystick
  input [5:0]						 joya,
`endif
		   
`ifdef ENABLE_DB9B
  // spare IO, used for 2nd joystick
  input [5:0]						 joyb,
`endif
   
`ifdef EXTERNAL_COMPANION
  // FPGA Companion
  input								 companion_din,
  output							 companion_dout,
  input								 companion_clk,
  input								 companion_ss,
  output							 companion_intn,
`endif
		   
`ifdef ENABLE_MIDI
  // MIDI/UART
  input								 midi_in,
  output							 midi_out,
`endif

`ifdef ENABLE_DRIVE_SOUNDS	   
  // BUZZER
  output							 buzzer,
`endif
		   
`ifdef ENABLE_HDMI
  // hdmi/tdms
  output							 tmds_clk_n,
  output							 tmds_clk_p,
  output [2:0]						 tmds_d_n,
  output [2:0]						 tmds_d_p,
`endif

`ifdef ENABLE_PA
  // i2s audio amplifier
  output							 hp_bck,
  output							 hp_ws,
  output							 hp_din,
  output							 pa_en,
`endif
		   
`ifdef ENABLE_LCD
  // internal lcd
  output							 lcd_dclk,
`ifdef LCD_HS
  output							 lcd_hs,		// lcd horizontal synchronization
`endif
`ifdef LCD_VS
  output							 lcd_vs,		// lcd vertical synchronization        
`endif
  output							 lcd_bl,		// lcd backlight enable
  output							 lcd_de,		// lcd data enable     
  output [`LCD_R-1:0]				 lcd_r,			// lcd red
  output [`LCD_G-1:0]				 lcd_g,			// lcd green
  output [`LCD_B-1:0]				 lcd_b,			// lcd blue		   
`endif

// some boards have PMOD ports. Sometimes these are used
// to connect an external companion. In that case the
// pmod pins are mapped to the companion_xxx port. But
// if the PMODs are available for general use, they
// are mapped here.
`ifdef PMOD0
  inout [7:0]						 pmod0,
`endif
		   
`ifdef PMOD1
  inout [7:0]						 pmod1,
`endif
		   
`ifdef PMOD2
  inout [7:0]						 pmod2,
`endif
		   
`ifdef INTERNAL_COMPANION		   
  // SPI connection to ob-board BL616. By default an external
  // connection is used with a M0S Dock
  input								 spi_sclk,
  input								 spi_csn,
  output							 spi_dir,
  input								 spi_dat,
  output							 spi_irqn,
`endif
		   
  // SD card slot
  output							 sd_clk,
  inout								 sd_cmd,		// MOSI
  inout [3:0]						 sd_dat			// 0: MISO	   
);
`default_nettype none
  
`ifdef ENABLE_DB9A
// physcial dsub9 joystick & mouse port 1 and 2
wire [5:0] db9_joy0 = { !joya[5], !joya[0], !joya[2], !joya[1], !joya[4], !joya[3] };   
`else
wire [5:0] db9_joy0 = 6'b000000;
`endif

`ifdef ENABLE_DB9B
wire [5:0] db9_joy1 = { !joyb[5], !joyb[0], !joyb[2], !joyb[1], !joyb[4], !joyb[3] }; 
`else
wire [5:0] db9_joy1 = 6'b000000;
`endif
   
// ========================== leds and buttons polarity  =====================

// there are always 6 'virtual' leds which are mapped to the physical ones
// of possible
wire [5:0]	led;
`ifdef LEDS_N
assign leds_n = ~led[`LEDS-1:0];
`else
assign leds = led[`LEDS-1:0];
`endif

`ifdef USER_N
 wire user = !user_n;
`endif
   
`ifdef RESET_N
 wire reset = !reset_n;
`endif
   
// ============================== clock generation ===========================
   
wire clk_pixel_x5;   
wire pll_lock;   
wire video_locked;
wire clk_28m;
wire clk_85m;
wire clk_85m_shifted;
wire clk_pixel;

amigaclks amigaclks (
	.clk_in(clk),
	.clk_7m(),
	.clk_28m(clk_28m),
	.clk_85m(clk_85m),
	.clk_sdram(clk_85m_shifted),
	.locked(pll_lock),
	.vidmode(1'b1),
	.clk_tmds(clk_pixel_x5),
	.clk_pixel(clk_pixel),
	.video_locked(video_locked)
);

wire rst_28m, rst_28m_n;
wire rst_85m, rst_85m_n;
wire rst_sdram, rst_sdram_n;

wire sdram_ready;

rst_sync rst_sync (
  .clk_28m(clk_28m),
  .clk_85m(clk_85m),
  .pll_lock(pll_lock),
  .sdram_ready(sdram_ready),
  .rst_28m(rst_28m),
  .rst_28m_n(rst_28m_n),
  .rst_85m(rst_85m),
  .rst_85m_n(rst_85m_n),
  .rst_sdram(rst_sdram),
  .rst_sdram_n(rst_sdram_n)
);

// 16 bit rom xor sum, may be used to check flash check
reg [15:0] xor16;   

/* ===================== debugging on PMODs ================= */
`ifdef PMOD_HEX_DEBUG
// map the pmods
wire [7:0] pmod_hexdebug;

assign `PMOD_HEX_DEBUG = pmod_hexdebug;

// --------------- HEX display ----------------

// The hex display shows a 16 bit ROM XOR sum.
// This should e.g. be 
   
/*
  Sipeed POMD-DTx2(sic) pin to segment mapping
 
  +-5-+
  0   4
  +-1-+   sel: 7
  2   6   7=1 -> left
  +-3-+   7=0 -> right
*/

reg [1:0] mux = 0;   
wire [7:0] seven_seg_value = (mux == 0)?xor16[15:8]:xor16[7:0];
   
reg	  sel;      
wire [3:0] nibble = sel?seven_seg_value[7:4]:seven_seg_value[3:0];   

wire [6:0] digit =
		   (mux == 2)?7'b0000010: // "-"
		   (nibble == 4'h0)?7'b1111101: (nibble == 4'h1)?7'b1010000:
		   (nibble == 4'h2)?7'b0111110: (nibble == 4'h3)?7'b1111010:
		   (nibble == 4'h4)?7'b1010011: (nibble == 4'h5)?7'b1101011:
		   (nibble == 4'h6)?7'b1101111: (nibble == 4'h7)?7'b1110000:
		   (nibble == 4'h8)?7'b1111111: (nibble == 4'h9)?7'b1111011:
		   (nibble == 4'ha)?7'b1110111: (nibble == 4'hb)?7'b1001111:
		   (nibble == 4'hc)?7'b0101101: (nibble == 4'hd)?7'b1011110:
		   (nibble == 4'he)?7'b0101111: 7'b0100111;
    
assign pmod_hexdebug = ~{sel, digit};

always @(posedge clk) begin
   reg [24:0] cnt;

   sel <= cnt[16];
   if(!cnt) begin
	  // count 0,1,2,0,1 ...
      if(mux < 2) mux <= mux + 1;
      else        mux <= 0;              
   end

   cnt <= cnt + 1;
end // always @ (posedge clk)
`endif
   
wire	clk7_en;
wire	clk7n_en;

// control signals generated by the user via the OSD
wire 	   osd_reset;   
wire [1:0] osd_chipmem;         // 0=512k, 1=1M, 2=1.5M, 3=2M
wire [1:0] osd_slowmem;         // 0=None, 1=512k, 2=1M, 3=1.5M
wire [1:0] osd_fastmem;         // 0=None, 1=2M, 2=4M, 3=5.5M (stolen from SlowRAM)
wire [1:0] osd_floppy_drives;
wire       osd_floppy_turbo;
wire       osd_floppy_wrprot;
wire       osd_ide_enable;
wire [2:0] osd_chipset;         // 0=OCS-A500, 1=OCS-A1000, 2=ECS, 6=AGA
wire [1:0] osd_cpu;             // 00=68000, 01=68010, 11=68020
wire       osd_video_mode;      // PAL (0=PAL, 1=NTSC)
wire [1:0] osd_video_screen;    // 0=standard, 1=overscan, 2=wide screen (jailbars)
wire [1:0] osd_video_filter;
wire [1:0] osd_video_scanlines;
`ifdef ENABLE_TURBO
wire [2:0] osd_turbo;           // 001=turbochip, 010=turbokick, 100=chipcache
`endif
wire       osd_joy_swap;        // 0=off, 1=on
wire [2:0] osd_volume;          // Mute=0, 1=25%, 2=50%, 3=75%, 4=100%
`ifdef ENABLE_HDMI
wire       osd_stereo_mix;      // 0=off, 1=on
`endif
wire [1:0] osd_kickstart;       // 1=1.3, 2=3.1, 3=3.2
`ifdef ENABLE_DRIVE_SOUNDS
wire 	   osd_drive_sounds;   	// 0 = disabled, 1 = enabled
`endif
`ifdef ENABLE_LCD
wire [7:0] osd_lcd_v_pos;       // -20 .. 20 vertical offset for lcd adjustment
`endif

`ifdef ENABLE_ROM_LOADER
wire	   rom_download_in_progress;	
`endif

// this is the reset that goes into the nanomig itself
reg nanomig_reset = 1;

always @(posedge clk_28m, posedge rst_28m) begin
    if (rst_28m)
        nanomig_reset <= 1'b1;
    else
        nanomig_reset <= !rom_done || reset || osd_reset || kbd_reset
`ifdef ENABLE_ROM_LOADER
                             || rom_download_in_progress
`endif
                             ;
end

// -------------------------- Companion MCU interface -----------------------

wire spi_io_dout;
wire spi_io_intn;   
wire spi_io_din;   
wire spi_io_ss; 
wire spi_io_clk;   
reg spi_ext;

`ifdef INTERNAL_COMPANION		   
assign spi_dir = spi_io_dout;
assign spi_irqn = spi_io_intn;
`endif

`ifdef EXTERNAL_COMPANION
assign companion_intn = spi_io_intn;
assign companion_dout = spi_io_dout;
`endif

`ifdef ENABLE_JTAGSELN
reg boot_button_detected = 1'b1;
always @(posedge pll_lock)
  boot_button_detected <= user || reset;   

// enable JTAG if any button has been pressed during boot and also once
// the external FPGA Companion has been seen
assign jtagseln = !(!pll_lock || boot_button_detected || spi_ext || bl616_jtagsel);
`endif
   
`ifdef EXTERNAL_COMPANION
`ifdef INTERNAL_COMPANION
// internal _and_ external companion are implemented
   
// by default the internal companion is being used. Once there is
// a select from the external spi, then the connection is
// being switched
always @(posedge clk_28m, posedge rst_28m) begin
   if(rst_28m)
     spi_ext <= 1'b0;
   else begin
      // spi_ext is activated once the external companions ss is
      // driven low by the companion. This means that a external
      // companion is connected and the FPGA switches its inputs to the
      // companion. Until then the inputs of the internal BL616 are
      // being used.
      if(companion_ss == 1'b0)
        spi_ext <= 1'b1;
   end
end // always @ (posedge clk_28m, posedge rst_28m)

// switch between internal SPI connected to the on-board bl616
// or to the external one possibly connected to an external companion
assign spi_io_din = spi_ext?companion_din:spi_dat;
assign spi_io_ss = spi_ext?companion_ss:spi_csn;
assign spi_io_clk = spi_ext?companion_clk:spi_sclk;
`endif
`endif
   
`ifndef EXTERNAL_COMPANION
`ifdef INTERNAL_COMPANION
// only internal compantion
assign spi_io_din = spi_dat;
assign spi_io_ss = spi_csn;
assign spi_io_clk = spi_sclk;
`endif
`endif
   
`ifdef EXTERNAL_COMPANION
`ifndef INTERNAL_COMPANION
// only external compantion
assign spi_io_din = companion_din;
assign spi_io_ss = companion_ss;
assign spi_io_clk = companion_clk;
`endif
`endif
   
`ifndef EXTERNAL_COMPANION
`ifndef INTERNAL_COMPANION
// neither internal nor external companion
$error "No companion enabled"
`endif   
`endif
   
// connect to ws2812 led. The rgb status led costs ~150 luts which the cache
// plus ide combination needs, so it is dropped when space is tight.
wire [23:0] ws2812_color;
`ifdef NO_WS2812
assign ws2812 = 1'b0;
`else
ws2812 #(.USE_CLK7_EN(1)) ws2812_inst (
    .clk(clk_28m),
    .clk7_en(clk7_en),
	.reset(rst_28m),
    .color(ws2812_color),
    .data(ws2812)
);
`endif

// interface to M0S MCU
wire       mcu_sys_strobe;        // mcu message byte valid for sysctrl
wire       mcu_hid_strobe;        // -"- hid
wire       mcu_osd_strobe;        // -"- osd
wire       mcu_sdc_strobe;        // -"- sdc
wire       mcu_start;             // first byte of MCU message

wire [7:0] mcu_data_out;  

wire [7:0] sys_data_out;  
wire [7:0] hid_data_out;  
wire [7:0] osd_data_out = 8'h55;  // OSD actually has no data output
wire [7:0] sdc_data_out;

mcu_spi mcu (
	 .clk(clk_28m),
	 .reset(rst_28m),

	 // SPI interface to FPGA Companion
     .spi_io_ss ( spi_io_ss ),
     .spi_io_clk( spi_io_clk  ),
     .spi_io_din( spi_io_din  ),
     .spi_io_dout( spi_io_dout ),

	 // byte wide data in/out to the submodules
     .mcu_sys_strobe(mcu_sys_strobe),
     .mcu_hid_strobe(mcu_hid_strobe),
     .mcu_osd_strobe(mcu_osd_strobe),
     .mcu_sdc_strobe(mcu_sdc_strobe),
     .mcu_start(mcu_start),
     .mcu_dout(mcu_data_out),
     .mcu_sys_din(sys_data_out),
     .mcu_hid_din(hid_data_out),
     .mcu_osd_din(osd_data_out),
     .mcu_sdc_din(sdc_data_out)
);

// decode SPI/MCU data received for human input devices (HID) and
// convert into Amiga compatible mouse and keyboard signals
wire [7:0] int_ack;
wire hid_int;
wire hid_iack = int_ack[1];
wire sdc_iack = int_ack[3];
wire sdc_int;
wire [7:0] hid_joy0;
wire [7:0] hid_joy1;
   
// signals to wire the floppy controller to the sd card
wire [7:0]  sd_rd;
wire [7:0]  sd_wr;
wire [7:0]  sd_rd_data;
wire [7:0]  sd_wr_data;
wire [31:0] sd_sector;  
wire [8:0]  sd_byte_index;
wire        sd_rd_byte_strobe;
wire        sd_busy, sd_done;
wire [63:0] sd_img_size;
wire [7:0]  sd_img_mounted;
reg         sd_ready;

`ifdef ENABLE_JTAGSELN
// if JTAGSELN usage is enabled, led[5] will indicate that JTAG is enabled
assign led[5] = !jtagseln;
assign led[4] = |sd_rd || |sd_wr;
`else   
assign led[5] = |sd_wr;
assign led[4] = |sd_rd;
`endif
   
`ifdef ENABLE_ROM_LOADER
// state machine handling kickstart upload from Companion
reg [2:0]	 kick_upload_state = 3'd0;
reg		     kick_is_256k; 
assign	     rom_download_in_progress = kick_upload_state >= 3'd1 && kick_upload_state <= 3'd3;
   
wire		 rom_data_available;   
wire [7:0]	 rom_data;
reg		     rom_data_strobe;
reg		     rom_data_byte_toggle;
   
reg [7:0]	 rom_data_lowbyte;   
reg [15:0]	 rom_data_word;   
reg [18:1]	 rom_data_addr;   
reg		     rom_data_word_we;

wire [2:0]   rom_selected;           // Index 0-7 of image selected by companion
wire		 rom_selection_strobe;   // image is being selected
wire		 kickrom_size_valid = (sd_img_size == 64'd524288 || sd_img_size == 64'd262144);
wire		 rom_accepted = (rom_selection_strobe && rom_selected == 3'd0) && kickrom_size_valid;

wire [18:1]	 rom_data_addr_max = ((kick_is_256k?'d262144:'d524288)/2)-1;

// The ROM uploader receives ROM data from the Companion and writes it into
// the area of sdram that is reserved for kickstart rom  
always @(posedge clk_28m, posedge rst_28m) begin
   if(rst_28m) begin
      kick_upload_state <= 3'd0;
      rom_data_word_we <= 1'b0;
	  kick_is_256k <= 1'b0;	  
   end else begin
      rom_data_strobe <= 1'b0;		 
      if(clk7_en && rom_data_word_we) begin
		 rom_data_word_we <= 1'b0;
		 if(rom_data_addr != rom_data_addr_max)
      	   rom_data_addr <= rom_data_addr + 18'd1;   
      end

      case(kick_upload_state)
		3'd0: begin
		   // FPGA Companion wants to upload a rom to slot 0 with 256k or 512k size
		   if(rom_selection_strobe) begin
			  // At this point rom_selected could be used to handle the different
			  // rom images appropriately. The Amiga/NanoMig only supports one rom image			  
			  if(rom_accepted) begin
				 $display("nanomig_rb.v: Request kickstart upload, size = %0d", sd_img_size);
				 kick_upload_state <= 3'd1;
				 kick_is_256k <= (sd_img_size == 64'd262144);
				 rom_data_byte_toggle <= 1'b0;
				 rom_data_addr <= 18'd0;
			  end else
				$display("nanomig_tb.v: Kickstart upload rejected, size = %0d", sd_img_size);
		   end
		end
		
		3'd1: begin
		   // sync to amiga 7 Mhz clock
		   if(clk7n_en)
			 kick_upload_state <= 3'd2;
		end
		
		3'd2: begin
		   // transfer kickstart from sd card fifo
		   // (byte) data is being read on both 7Mhz edges, so 16 bit data is ready
		   // every positive 7 Mhz edge
		   if(rom_data_available) begin
			  // odd byte on falling edge
			  if(clk7n_en && !rom_data_byte_toggle) begin		 
				 rom_data_lowbyte <= rom_data;
				 rom_data_strobe <= 1'b1;  // notify SD card driver that byte has been read
				 rom_data_byte_toggle <= 1'b1;				 
			  end
			  // even byte on rising edge
			  if(clk7_en && rom_data_byte_toggle) begin
				 rom_data_word <= { rom_data_lowbyte, rom_data };				 
				 rom_data_strobe <= 1'b1;  // notify SD card driver that byte has been read
				 rom_data_word_we <= 1'b1; // 16 bit data is ready
				 rom_data_byte_toggle <= 1'b0;				 
				 
				 // check if kickstart is complete
				 if(rom_data_addr == rom_data_addr_max)
				   kick_upload_state <= 3'd3;
			  end
		   end	   
		end // case: 3'd2
		
		3'd3:
		  if(clk7_en) begin
			 $display("nanomig_tb.v: ROM upload complete");		    
			 kick_upload_state <= 3'd4;
		  end
		
		3'd4:
		  kick_upload_state <= 3'd0;
		
      endcase	 
   end   
end
`endif // ENABLE_ROM_LOADER 

sd_card #(
    .CLK_DIV(3'd0),                  // for 28 Mhz clock
    .IMAGE_FIFO_BITS(9)              // ROM transfer fifo size = 512
) sd_card (
    .rstn(rst_28m_n),               // rstn active-low, 1:working, 0:reset
    .clk(clk_28m),                   // clock
  
    // SD card signals
    .sdclk(sd_clk),
    .sdcmd(sd_cmd),
    .sddat(sd_dat),

    // mcu interface
    .data_strobe(mcu_sdc_strobe),
    .data_start(mcu_start),
    .data_in(mcu_data_out),
    .data_out(sdc_data_out),

    // output file/image information. Image size is e.g. used by fdc to 
    // translate between sector/track/side and lba sector
    .image_mounted(sd_img_mounted),
    .image_size(sd_img_size),           // length of image file

`ifdef ENABLE_ROM_LOADER
    // rom download interface
    .rom_image_selected(rom_selected),  // image_size is valid for this
    .rom_image_selection_strobe(rom_selection_strobe),
    .rom_image_accepted(rom_accepted),
    .rom_image_data_available(rom_data_available),
    .rom_image_data(rom_data),
    .rom_image_data_strobe(rom_data_strobe),
`endif // ENABLE_ROM_LOADER
		   
    // interrupt to signal communication request
    .irq(sdc_int),
    .iack(sdc_iack),

    // user read sector command interface (sync with clk32)
    .rstart(sd_rd), 
    .wstart(sd_wr), 
    .rsector(sd_sector),
    .rbusy(sd_busy),
    .rdone(sd_done),

    // sector data output interface (sync with clk32)
    .inbyte(sd_wr_data),
    .outen(sd_rd_byte_strobe), // when outen=1, a byte of sector content is read out from outbyte
    .outaddr(sd_byte_index),   // outaddr from 0 to 511, because the sector size is 512
    .outbyte(sd_rd_data)       // a byte of sector content
);

// keyboard and mouse interface to Minimig
wire [2:0] mouse_buttons; // mouse buttons
wire	   kbd_mouse_level;  
wire [1:0] kbd_mouse_type;  
wire [7:0] kbd_mouse_data;  
wire       kbd_reset;      // keyboard reset (Ctrl+LAmiga+RAmiga)

wire keyboard_ack;

hid hid (
        .clk(clk_28m),
        .reset(rst_28m),

         // interface to receive user data from MCU (mouse, kbd, ...)
        .data_in_strobe(mcu_hid_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),
        .data_out(hid_data_out),

        // input local db9 port events to be sent to MCU. Changes also trigger
        // an interrupt, so the MCU doesn't have to poll for joystick events
        .db9_port( db9_joy0 ),
        .irq( hid_int ),
        .iack( hid_iack ),

        // keyboard & mouse
        .mouse_buttons(mouse_buttons), // mouse buttons
        .kbd_mouse_level(kbd_mouse_level),
        .kbd_mouse_type(kbd_mouse_type),
        .kbd_mouse_data(kbd_mouse_data),
        .keyboard_ack(keyboard_ack),
        .vsync_n(vs_n),

        .kbd_reset(kbd_reset),
        .joystick0(hid_joy0),
        .joystick1(hid_joy1)
);

`ifdef ENABLE_AT_MODEM
// serial port <-> FPGA Companion (virtual AT modem)
wire [31:0] serial_status;
wire [7:0]  serial_tx_available;
wire        serial_tx_strobe;
wire [7:0]  serial_tx_data;
wire [7:0]  serial_rx_available;
wire        serial_rx_strobe;
wire [7:0]  serial_rx_data;
`endif

`ifdef ENABLE_RTC
wire [11:0] rtc;                // rtc/time data
`endif

sysctrl #(
`ifdef ENABLE_AGA
        .AGA(1)
`endif
        ) sysctrl (
        .clk(clk_28m),
        .reset(rst_28m),

         // interface to send and receive generic system control
        .data_in_strobe(mcu_sys_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),
        .data_out(sys_data_out),

        // values controlled by the OSD
	.system_reset(osd_reset),
	.system_floppy_drives(osd_floppy_drives),
	.system_floppy_turbo(osd_floppy_turbo),
	.system_floppy_wrprot(osd_floppy_wrprot),
	.system_ide_enable(osd_ide_enable),
	.system_chipset(osd_chipset),
	.system_cpu(osd_cpu),
	.system_video_mode(osd_video_mode),
	.system_video_screen(osd_video_screen),
	.system_video_filter(osd_video_filter),
	.system_video_scanlines(osd_video_scanlines),
	.system_chipmem(osd_chipmem),
	.system_slowmem(osd_slowmem),
	.system_fastmem(osd_fastmem),
`ifdef ENABLE_TURBO
	.system_turbo(osd_turbo),
`endif
	.system_joy_swap(osd_joy_swap),
	.system_volume(osd_volume),
`ifdef ENABLE_HDMI
	// only hdmi has stereo output
	.system_stereo_mix(osd_stereo_mix),
`endif
`ifdef ENABLE_LCD
    .system_lcd_v_pos(osd_lcd_v_pos),
`endif
  	.system_kickstart(osd_kickstart),
`ifdef ENABLE_DRIVE_SOUNDS
	.system_drive_sounds(osd_drive_sounds),
`endif
        .int_out_n(spi_io_intn),
        .int_in( { 4'b0000, sdc_int, 1'b0, hid_int, 1'b0 }),
        .int_ack( int_ack ),

`ifdef ENABLE_AT_MODEM
        // port io (used to expose the serial port)
        .port_status(serial_status),
        .port_out_available(serial_tx_available),
        .port_out_strobe(serial_tx_strobe),
        .port_out_data(serial_tx_data),
        .port_in_available(serial_rx_available),
        .port_in_strobe(serial_rx_strobe),
        .port_in_data(serial_rx_data),
`endif

`ifdef ENABLE_RTC
		.rtc(rtc),
`endif

        .buttons( {user, reset} ),
        .leds(),
        .color(ws2812_color)
);

// digital 12 bit video
wire display_pal, long_frame, interlace;
wire [31:0] native_timing;

wire [3:0] red;
wire [3:0] green;
wire [3:0] blue;

wire [5:0] video_red;
wire [5:0] video_green;
wire [5:0] video_blue;

wire hs, vs;
reg hs_n, vs_n;

reg [11:0] osd_rgb;

`ifdef ENABLE_HDMI
wire hdmi_reset_request = !pll_lock || !video_locked;
(* ASYNC_REG = "TRUE" *) reg [1:0] hdmi_reset_sync = 2'b11;

always @(posedge clk_pixel or posedge hdmi_reset_request) begin
    if (hdmi_reset_request) hdmi_reset_sync <= 2'b11;
    else hdmi_reset_sync <= {hdmi_reset_sync[0], 1'b0};
end

wire osd_pixel_request;
wire osd_frame_request;

// Launch the native RGB and hsync / vsync half a chipset cycle before its next rising edge.
always @(negedge clk_28m) begin
    osd_rgb <= {red, green, blue};
    hs_n    <= hs;
    vs_n    <= vs;
end

osd_u8g2 osd_u8g2 (
        .pixel_clk(clk_pixel),
        .pixel_reset(hdmi_reset_sync[1]),
        .pixel_request(osd_pixel_request),
        .frame_request(osd_frame_request),

        .r_in({osd_rgb[11:8], 2'b00}),
        .g_in({osd_rgb[7:4],  2'b00}),
        .b_in({osd_rgb[3:0],  2'b00}),

        .clk(clk_28m),
        .reset(rst_28m),

        .data_in_strobe(mcu_osd_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),

        .r_out(video_red),
        .g_out(video_green),
        .b_out(video_blue)
);

`else
// Pass-through for LCD-variant which uses same clock for video output
always @(*) begin
    osd_rgb = {red, green, blue};
    hs_n    = hs;
    vs_n    = vs;
end

osd_u8g2_lcd osd_u8g2 (
        .hs(hs_n),
        .vs(vs_n),

        .r_in({osd_rgb[11:8], 2'b00}),
        .g_in({osd_rgb[7:4],  2'b00}),
        .b_in({osd_rgb[3:0],  2'b00}),

        .clk(clk_28m),
        .reset(rst_28m),

        .data_in_strobe(mcu_osd_strobe),
        .data_in_start(mcu_start),
        .data_in(mcu_data_out),

        .r_out(video_red),
        .g_out(video_green),
        .b_out(video_blue)
);
`endif

/* ---------------------- Minimig chipset ----------------------- */

// two 15 bit audio channels
wire [14:0] audio_left;
wire [14:0] audio_right;   

// Map Joysticks 

            // map first HID/USB joystick into first amiga joystick port
            // wire in db9 joystick & mouse
wire [7:0] physical_port_1 = { 
               hid_joy0[7], 
               hid_joy0[6], 
              (hid_joy0[5] | db9_joy0[5]), 
              (hid_joy0[4] | db9_joy0[4]),
              (hid_joy0[3] | db9_joy0[3]), 
              (hid_joy0[2] | db9_joy0[2]),
              (hid_joy0[1] | db9_joy0[1]),
              (hid_joy0[0] | db9_joy0[0]) };   

            // map second HID/USB joystick into second amiga joystick port
            // wire in db9 joystick
wire [7:0] physical_port_2 = { 
               hid_joy1[7], 
               hid_joy1[6], 
			  (hid_joy1[5] | db9_joy1[5]),
              (hid_joy1[4] | db9_joy1[4]),
              (hid_joy1[3] | db9_joy1[3]), 
              (hid_joy1[2] | db9_joy1[2]),
              (hid_joy1[1] | db9_joy1[1]),
              (hid_joy1[0] | db9_joy1[0]) }; 
              
wire [7:0] joystick0;
wire [7:0] joystick1;

// Swap Joysticks 

assign joystick0 = osd_joy_swap ? physical_port_1 : physical_port_2;
assign joystick1 = osd_joy_swap ? physical_port_2 : physical_port_1;

wire [23:1] cpu_a;
wire cpu_as_n, cpu_lds_n, cpu_uds_n;
wire cpu_rw, cpu_dtack_n;
wire [2:0] ipl_n;
wire [15:0] cpu_din, cpu_dout;       

// Minimig ram/rom interface
wire [23:1] ram_a;
wire [15:0] ram_din;
wire [15:0] ram_dout;
wire 	    ram_we_n;
wire [1:0]  ram_be;
wire 	    ram_oe_n;
wire		ram_refresh;   

wire fastram_sel;
wire [23:1] fastram_addr;
wire fastram_lds;
wire fastram_uds;
wire [15:0] fastram_dout;
wire [15:0] fastram_din;
wire [1:0] fastram_be = {fastram_uds,fastram_lds};  
wire fastram_wr;
wire fastram_ready;
   
wire [15:0] sdram_dout;
wire [47:0] chip48;         // upper 48 bits of 64 bit aligned chipram reads (AGA fmode>0)
wire [47:0] fastram_dout48; // wide read data of the cpu cache port

assign ram_din = sdram_dout;

// pack config values into minimig config
wire [5:0] chipset_config = { 1'b0,osd_chipset,osd_video_mode,1'b0 };

`ifdef DISABLE_TG68K_010
// disabling the ability to select 010 cpu saves some luts
wire [1:0] cpu_config = { |osd_cpu ? 2'b11 : 2'b00 };
`else
wire [1:0] cpu_config = { osd_cpu };
`endif
   
wire [7:0] memory_config = { 4'b0_000, osd_slowmem, osd_chipmem };   
wire [2:0] fastram_config = { 1'b0, osd_fastmem };   
`ifdef ENABLE_TURBO
wire [2:0] turbo_config = { osd_turbo };
`endif
wire [3:0] floppy_config = { osd_floppy_drives, osd_floppy_wrprot, osd_floppy_turbo };
wire [3:0] video_config = { osd_video_filter, osd_video_scanlines };   
`ifdef ENABLE_IDE
// FIXME - setting ide_config[5] prevents minimig from using
// fast chipset bus for GAYLE, which is by default in use
// when 68020 CPU is selected; we may connect fast chip bus
// to GAYLE and set ide_config[5] to 0 to improve performance
wire [5:0] ide_config = { 5'b10000, osd_ide_enable };   
`endif
   
wire fdd_step_n;

`ifndef ENABLE_IDE
assign led[2] = 1'b0;
`endif

`ifdef QSPI_KICKSTART
// the kickstart is read from the spi flash, see flash_qspi below
`ifdef ENABLE_CACHE
wire        kick_req;          // toggles for each read of a line of four words
wire [18:3] kick_addr;         // line offset in the 512k rom (byte address bits)
wire [63:0] kick_data;
wire        kick_ack;          // follows kick_req when kick_data is valid
wire        kick_bus_req;      // a single word is wanted, for a read past the cache
wire [18:1] kick_bus_addr;     // word offset in the 512k rom (byte address bits)
wire [15:0] kick_bus_data;
wire        kick_bus_rdy;      // kick_bus_data will be there in time
`else
wire        kick_sel;          // the 68000 bus: the address is in the kickstart
wire [18:1] kick_addr;         // word offset in the 512k rom (byte address bits)
wire        kick_as_n;
wire        kick_rw;
wire [15:0] kick_data;
`endif
`endif

nanomig nanomig
(
 .clk_sys(clk_28m),
 .reset(nanomig_reset),
 .por(rst_28m),

 .clk7_en(clk7_en),
 .clk7n_en(clk7n_en),

 .pwr_led(led[0]),
 .fdd_led(led[1]),
 .fdd_step_n(fdd_step_n),
`ifdef ENABLE_IDE
 .hdd_led(led[2]),
`endif
 
 .memory_config(memory_config),
 .fastram_config(fastram_config),
 .cpu_config(cpu_config),
 .chipset_config(chipset_config),
 .floppy_config(floppy_config),
 .video_config(video_config),
`ifdef ENABLE_TURBO
 .turbo_config(turbo_config),
`endif
`ifdef ENABLE_IDE
 .ide_config(ide_config),
`endif

 // video
 .hs(hs), // horizontal sync
 .vs(vs), // vertical sync
 .display_pal(display_pal),
 .native_timing(native_timing),
 .long_frame(long_frame),
 .interlace(interlace),
 .r(red),
 .g(green),
 .b(blue),

`ifdef ENABLE_RTC
 // real time clock (from ntp)
 .rtc(rtc),
`endif

 .audio_left(audio_left),
 .audio_right(audio_right),

 // uart interface 
`ifdef ENABLE_MIDI
 .uart_rx(midi_in),
 .uart_tx(midi_out),
`else
 .uart_rx(1'b1),
 .uart_tx(),
`endif
 
`ifdef ENABLE_AT_MODEM
 .serial_status(serial_status),
 .serial_tx_available(serial_tx_available),
 .serial_tx_strobe(serial_tx_strobe),
 .serial_tx_data(serial_tx_data),
 .serial_rx_available(serial_rx_available),
 .serial_rx_strobe(serial_rx_strobe),
 .serial_rx_data(serial_rx_data),
`endif
 
 // keyboard & mouse				 
 .mouse_buttons(mouse_buttons), // mouse buttons
 .kbd_mouse_level(kbd_mouse_level),  
 .kbd_mouse_type(kbd_mouse_type),  
 .kbd_mouse_data(kbd_mouse_data),
 .keyboard_ack(keyboard_ack),
 .joystick0(joystick0),
 .joystick1(joystick1),
				 
 // sd card interface for floppy disk and hdd emulation
 .sdc_img_size(sd_img_size),
 .sdc_img_mounted(sd_img_mounted), 
 .sdc_rd(sd_rd),
 .sdc_wr(sd_wr),
 .sdc_sector(sd_sector),
 .sdc_busy(sd_busy),
 .sdc_done(sd_done), 
 .sdc_byte_in_strobe(sd_rd_byte_strobe),
 .sdc_byte_addr(sd_byte_index),
 .sdc_byte_in_data(sd_rd_data),
 .sdc_byte_out_data(sd_wr_data),
 
 // (s)ram interface
 .ram_data(ram_dout),       // sram data bus
 .ram_address(ram_a),       // sram address bus
 .ramdata_in(ram_din),      // sram data bus in
 ._ram_bhe(ram_be[1]),      // sram upper byte select
 ._ram_ble(ram_be[0]),      // sram lower byte select
 ._ram_we(ram_we_n),        // sram write enable
 ._ram_oe(ram_oe_n),        // sram output enable
`ifdef ENABLE_AGA
 .chip48(chip48),
`else
 .chip48(48'b0),
`endif
 .refresh(ram_refresh),
 
 .fastram_sel(fastram_sel),
 .fastram_addr(fastram_addr),
 .fastram_lds(fastram_lds),
 .fastram_uds(fastram_uds),
 .fastram_dout(fastram_dout),
`ifdef ENABLE_CACHE
 .fastram_dout48(fastram_dout48),
`else
 .fastram_dout48(48'b0),
`endif
 .fastram_din(fastram_din),
 .fastram_wr(fastram_wr),
 .fastram_ready(fastram_ready)
`ifdef QSPI_KICKSTART
`ifdef ENABLE_CACHE
 ,.kick_req(kick_req),
 .kick_addr(kick_addr),
 .kick_data(kick_data),
 .kick_ack(kick_ack),
 .kick_bus_req(kick_bus_req),
 .kick_bus_addr(kick_bus_addr),
 .kick_bus_data(kick_bus_data),
 .kick_bus_rdy(kick_bus_rdy)
`else
 ,.kick_sel(kick_sel),
 .kick_addr(kick_addr),
 .kick_as_n(kick_as_n),
 .kick_rw(kick_rw),
 .kick_data(kick_data)
`endif
`endif
);

wire flash_ready;

reg flash_ready_d1;
reg flash_ready_d2;

// synchronize flash_ready signal to 28MHz clock domain
always @(posedge clk_28m, posedge rst_28m) begin
   if (rst_28m) begin
      flash_ready_d1 <= 1'b0;
      flash_ready_d2 <= 1'b0;
   end else begin
      flash_ready_d1 <= flash_ready;
      flash_ready_d2 <= flash_ready_d1;
   end
end

`ifndef DEFAULT_FLASH_ADDR
 `define DEFAULT_FLASH_ADDR 23'h200000
`endif

`ifdef QSPI_KICKSTART
/* -------------- kickstart read directly from the spi flash ---------------- */
// The kickstart isn't copied into the sdram. The cpu reads it from the flash
// whenever it needs it (see misc/flash_qspi.v and the kick port in nanomig.v)
`ifdef ENABLE_ROM_LOADER
`error "QSPI_KICKSTART can't be used with ENABLE_ROM_LOADER, the rom isn't read from the sdram"
`endif

// the 512k block of the flash holding the selected rom (word address
// bits 22:18, i.e. byte address bits 23:19), the offset in the rom fills the
// rest
reg  [22:18] kick_rom_block;

// flash word addresses of the roms, as the rom copy below uses them
localparam [22:0] KICK13_ADDR = 23'h380000;           // Kickstart 1.3 (at 7,0 MB)
localparam [22:0] KICK31_ADDR = `DEFAULT_FLASH_ADDR;  // Kickstart 3.1 (at 4,0 MB)
localparam [22:0] KICK32_ADDR = 23'h3C0000;           // Kickstart 3.2 (at 7,5 MB)

// The Amiga is held in reset until the flash is ready and while the rom is
// being switched. minimig samples its reset input with clk7_en, so it's held
// for four 7MHz cycles at least.
reg  [1:0]  osd_kickstart_last = 2'b00;
reg  [2:0]  kick_switch_cnt    = 3'd0;
wire        rom_done = flash_ready_d2 && kick_switch_cnt[2];
assign led[3] = !rom_done;

always @(posedge clk_28m) begin
   osd_kickstart_last <= osd_kickstart;

   if (rst_28m || osd_kickstart != osd_kickstart_last)
      kick_switch_cnt <= 3'd0;
   else if (clk7n_en && !kick_switch_cnt[2])
      kick_switch_cnt <= kick_switch_cnt + 3'd1;

   if (!rom_done) begin
`ifdef ENABLE_KICKSWITCH
      case(osd_kickstart)
        2'b00:   kick_rom_block <= KICK13_ADDR[22:18];
        2'b01:   kick_rom_block <= KICK31_ADDR[22:18];
        2'b10:   kick_rom_block <= KICK32_ADDR[22:18];
        default: kick_rom_block <= KICK31_ADDR[22:18];
      endcase
`else
      kick_rom_block <= KICK31_ADDR[22:18];
`endif
   end
end

`else // QSPI_KICKSTART
/* -------------- state machine copying data from flash to sdram ---------------- */

reg  [22:0] flash_addr = `DEFAULT_FLASH_ADDR;
reg  [17:0] flash_ram_addr = 18'h0;
reg  [19:0] word_count = 20'h40000;

wire [15:0] flash_dout;
reg         flash_cs;
wire        flash_data_strobe;
wire        flash_busy;
reg         flash_ram_write;

// once the copy counter has run to zero, all rom has been copied
wire        rom_done = (word_count == 20'd0);

`ifdef ENABLE_ROM_LOADER
assign led[3] = !rom_done || rom_download_in_progress;
`else
assign led[3] = !rom_done;
`endif

/* -------------- detect osd_kickstart change and trigger reload ---------------- */
reg [1:0] osd_kickstart_last = 2'b00;
reg       kickstart_reload   = 1'b0;

always @(posedge clk_28m) begin
  osd_kickstart_last <= osd_kickstart;
  kickstart_reload   <= (osd_kickstart != osd_kickstart_last);
end

localparam FLASH_STATE_INIT  = 0;
localparam FLASH_STATE_READ  = 1;
localparam FLASH_STATE_WAIT  = 2;
localparam FLASH_STATE_WRITE = 3;
localparam FLASH_STATE_NEXT  = 4;

reg [2:0] flash_state;

always @(posedge clk_28m, posedge rst_28m, posedge reset) begin
  if (rst_28m || reset || kickstart_reload) begin
    flash_state <= FLASH_STATE_INIT;

  end else begin
    case (flash_state)
      FLASH_STATE_INIT: begin
        if (clk7n_en && flash_ready_d2) begin
`ifdef ENABLE_KICKSWITCH
          case(osd_kickstart)
                  2'b00: flash_addr <= 23'h380000;          // Kickstart 1.3 (at 7,0 MB)
                  2'b01: flash_addr <= `DEFAULT_FLASH_ADDR; // Kickstart 3.1 (at 4,0 MB)
                  2'b10: flash_addr <= 23'h3C0000;          // Kickstart 3.2 (at 7,5 MB)
             default: flash_addr <= `DEFAULT_FLASH_ADDR;			 
          endcase // case (osd_kickstart)
`else
		  flash_addr <= `DEFAULT_FLASH_ADDR;
`endif
          flash_ram_addr <= 18'h0;
          word_count     <= 20'h40000;

          flash_cs        <= 0;
          flash_ram_write <= 0;
          flash_state     <= FLASH_STATE_READ;

		  xor16 <= 16'h0000;	   
        end
      end
      FLASH_STATE_READ: begin
        if (word_count != 20'd0) begin
          flash_cs    <= 1;
          flash_state <= FLASH_STATE_WAIT;
        end
      end
      FLASH_STATE_WAIT: begin
        if (flash_busy) begin
          flash_cs    <= 0;
          flash_state <= FLASH_STATE_WRITE;
        end
      end
      FLASH_STATE_WRITE: begin
        if (!flash_busy && clk7_en) begin
          flash_ram_write <= 1;
          flash_state     <= FLASH_STATE_NEXT;

		  xor16 <= xor16 ^ flash_dout;
        end
      end
      FLASH_STATE_NEXT: begin
        if (clk7n_en) begin
          flash_ram_write <= 0;
          flash_ram_addr  <= flash_ram_addr + 1;
          flash_addr      <= flash_addr + 23'd1;
          flash_state     <= FLASH_STATE_READ;
          word_count      <= word_count - 20'd1;
        end
      end
      default: begin
        flash_state <= FLASH_STATE_INIT;
      end
    endcase
  end
end
`endif // QSPI_KICKSTART

// ----------------------------- SDRAM ---------------------------------

// there's a total of 16 sdram segments of 512kBytes. The last
// one is being used to store the kick romm

wire        sdram_access  = (!ram_oe_n || !ram_we_n);
wire	    sdram_rw      = !ram_we_n;


// multiplex ram input to the sources
//  1. the minimig addressing ram during regular operation
//  2. flash rom being copied to ram after core load
`ifdef ENABLE_ROM_LOADER
//  3. flash rom download to ram initiated by the companion
`endif

wire		sdram_cs      =
`ifndef QSPI_KICKSTART
			!rom_done?flash_ram_write:
`endif
`ifdef ENABLE_ROM_LOADER
			rom_download_in_progress?rom_data_word_we:
`endif
			sdram_access;

wire        sdram_sync    = clk7_en;
   
wire		sdram_refresh = 
`ifndef QSPI_KICKSTART
			!rom_done?1'b0:
`endif
`ifdef ENABLE_ROM_LOADER
			rom_download_in_progress?1'b0:
`endif
			ram_refresh;

wire [15:0] sdram_din     =
`ifndef QSPI_KICKSTART
			!rom_done?flash_dout:                    // initial rom download from flash
`endif
`ifdef ENABLE_ROM_LOADER
			rom_download_in_progress?rom_data_word:  // rom download from sd card
`endif
			ram_dout;                                // regular operation
   
wire [1:0]  sdram_be      =
`ifndef QSPI_KICKSTART
			!rom_done?2'b00:                         // flash download always does word access
`endif
`ifdef ENABLE_ROM_LOADER
			rom_download_in_progress?2'b00:          //          -"-
`endif
			ram_be;                                  // byte enable during regular operation is via ds[1:0]

// check if the sdram access goes into the ram segments used to store kickrom
wire		 minimig_is_accessing_rom = ram_a[22:19] == 4'b1111;
`ifdef ENABLE_ROM_LOADER
// ... and if a 256k kick has been downloaded
wire		 minimig_is_accessing_256k_rom = kick_is_256k && minimig_is_accessing_rom;   
`endif

wire		sdram_we      = 
`ifndef QSPI_KICKSTART
			!rom_done?flash_ram_write:               // flash download write enable			
`endif
`ifdef ENABLE_ROM_LOADER
			rom_download_in_progress?rom_data_word_we:
`endif
			// the following test is needed as the rom kick area is also accessible to the
			// minimig through the fastram area at $780000
			(sdram_rw && !minimig_is_accessing_rom); // regular ram write as requested by the cpu or chipset

wire [21:0] sdram_addr    = 
`ifndef QSPI_KICKSTART
			!rom_done?{4'b1111, flash_ram_addr}:                // initial rom download from flash
`endif
`ifdef ENABLE_ROM_LOADER
			rom_download_in_progress?{4'b1111, rom_data_addr}:  // rom download from sd card
			minimig_is_accessing_256k_rom?{ram_a[22:19],1'b0,ram_a[17:1]}:  // regular rom access into 256k kickstart
`endif
			ram_a[22:1];                                        // regular operation

assign O_sdram_clk = clk_85m_shifted;

localparam CHIP48_BURST = 0
`ifdef ENABLE_AGA
    | 1
`endif
`ifdef ENABLE_CACHE
    | 1
`endif
;

// if no cpu is explicitely enabled, then the fx68k is being used
`ifndef ENABLE_TG68K
  `ifndef ENABLE_FX68K
    `define ENABLE_FX68K
  `endif
`endif
   
sdram #(
    .DATA_WIDTH(`SDRAM_DATA_WIDTH),
    .RAS_WIDTH(`SDRAM_RAS_WIDTH),
    .CAS_WIDTH(`SDRAM_CAS_WIDTH),
`ifdef SDRAM_SYNC_DELAY
	.SYNC_DELAY(`SDRAM_SYNC_DELAY),
`endif
    .CHIP48_BURST(CHIP48_BURST)   // the wide 64 bit fetch AGA or cache needs
) sdram (
	.sd_data    ( IO_sdram_dq   ), // 32 bit bidirectional data bus
	.sd_addr    ( O_sdram_addr  ), // 11 bit multiplexed address bus
	.sd_dqm     ( O_sdram_dqm   ), // two byte masks
	.sd_ba      ( O_sdram_ba    ), // two banks
	.sd_cs      ( O_sdram_cs_n  ), // a single chip select
	.sd_we      ( O_sdram_wen_n ), // write enable
	.sd_ras     ( O_sdram_ras_n ), // row address select
	.sd_cas     ( O_sdram_cas_n ), // columns address select
`ifdef SDRAM_CKE
	.sd_cke     ( O_sdram_cke   ), // SDRAM clock enable
`endif
		 
	// cpu/chipset interface
	.clk        ( clk_85m       ), // sdram is accessed at 85MHz
	.reset_n    ( rst_sdram_n   ), // init signal after FPGA config to initialize RAM

	.ready      ( sdram_ready   ), // ram is ready and has been initialized
	.sync       ( sdram_sync    ), // rising edge of sync is begin of a memory cycle
	.refresh    ( sdram_refresh ), // refresh cycle

	.din        ( sdram_din     ), // data input from chipset/cpu
	.dout       ( sdram_dout    ),
	.dout48     ( chip48        ), // wide fetch data for AGA fmode>0
	.addr       ( sdram_addr    ), // 22 bit word address
	.ds         ( sdram_be      ), // upper/lower data strobe
	.cs         ( sdram_cs      ), // cpu/chipset requests read/wrie
	.we         ( sdram_we      ),  // cpu/chipset requests write

	.p2_din        ( fastram_din     ), // data input from chipset/cpu
	.p2_dout       ( fastram_dout    ),
	.p2_dout48     ( fastram_dout48  ), // wide read data for the cache line fills
	.p2_addr       ( fastram_addr    ), // 22 bit word address
	.p2_ds         ( fastram_be      ), // upper/lower data strobe
	.p2_cs         ( fastram_sel     ), // cpu/chipset requests read/wrie
	.p2_we         ( fastram_wr      ),  // cpu/chipset requests write
	.p2_ack        ( fastram_ready   )
);

// run the flash a 85MHz. Without QSPI_KICKSTART this is only used at
// power-up to copy kickstart from flash to sdram
`ifdef FLASH_CLOCK_NO_SHIFT
assign mspi_clk = clk_85m;   
`else   
assign mspi_clk = clk_85m_shifted;   
`endif
   
`ifdef QSPI_KICKSTART
flash_qspi #(
`ifndef ENABLE_CACHE
    .WORD_READS(1),            // single words, in time for a 68000 bus cycle
`endif
`ifdef FLASH_READ_DELAY
    .READ_DELAY(`FLASH_READ_DELAY)
`else
    .READ_DELAY(0)
`endif
)
flash (
    .clk       ( clk_85m     ),
    .resetn    ( rst_85m_n   ),
    .sync      ( sdram_sync  ),
    .ready     ( flash_ready ),

`ifdef ENABLE_CACHE
    .req       ( kick_req    ),
    .addr      ( { kick_rom_block, kick_addr } ),
    .data      ( kick_data   ),
    .ack       ( kick_ack    ),
    .bus_sel   ( 1'b0        ),
    .bus_as_n  ( 1'b1        ),
    .bus_rw    ( 1'b1        ),
    .bus_addr  ( { kick_rom_block, kick_bus_addr } ),
    .bus_data  ( kick_bus_data ),
    .bus_req   ( kick_bus_req ),
    .bus_rdy   ( kick_bus_rdy ),
`else
    .req       ( 1'b0        ),
    .addr      ( 21'd0       ),
    .data      (             ),
    .ack       (             ),
    .bus_sel   ( kick_sel    ),
    .bus_as_n  ( kick_as_n   ),
    .bus_rw    ( kick_rw     ),
    .bus_addr  ( { kick_rom_block, kick_addr } ),
    .bus_data  ( kick_data   ),
    .bus_req   ( 1'b0        ),
    .bus_rdy   (             ),
`endif

    .mspi_cs   ( mspi_cs     ),
    .mspi_di   ( mspi_di     ),
    .mspi_hold ( mspi_hold   ),
    .mspi_wp   ( mspi_wp     ),
    .mspi_do   ( mspi_do     )
);
`else
flash #(
`ifdef FLASH_PIN_REG
		.PIN_REG(1),
`endif
`ifdef FLASH_READ_DELAY
		.READ_DELAY(`FLASH_READ_DELAY)
`else
		.READ_DELAY(0)
`endif
) 
flash (
    .clk       ( clk_85m     ),
    .resetn    ( rst_85m_n   ),
    .ready     ( flash_ready ),

    .address   ( flash_addr  ),
    .cs        ( flash_cs    ),
    .dout      ( flash_dout  ),
	.busy      ( flash_busy  ),

    .mspi_cs   ( mspi_cs     ),
    .mspi_di   ( mspi_di     ),
    .mspi_hold ( mspi_hold   ),
    .mspi_wp   ( mspi_wp     ),
    .mspi_do   ( mspi_do     )
);
`endif

/* -------------------- video and audio -------------------- */

`ifdef ENABLE_HDMI
/* -------------------- HDMI video and audio -------------------- */

wire [7:0] hdmi_offset_x = (osd_video_screen == 2'd2) ? 8'd106 :
                           (osd_video_screen == 2'd1) ? 8'd138 : 8'd162;

wire [6:0] hdmi_offset_y = 7'd46;

// latch audio, so it's stable during 48khz transfer
reg [15:0] audio_reg [2]; // 16 bit signed audio for HDMI

// Sign-extend inputs to 16-bit BEFORE mixing  intermediate sum
// cannot overflow, result always fits back in 15 bit.
wire signed [15:0] audio_left_s  = {{1{audio_left[14]}},  audio_left};
wire signed [15:0] audio_right_s = {{1{audio_right[14]}}, audio_right};

reg signed [14:0] mixed_audio_left;
reg signed [14:0] mixed_audio_right;
reg signed [14:0] scaled_audio_left;
reg signed [14:0] scaled_audio_right;

// generate 48khz audio clock
// An integer divider cannot hit 48kHz: 28500000 / 48000 / 2 = 296.88, and the
// truncation leaves the stream running fast, which makes sinks drop a chunk of
// audio every few seconds. A phase accumulator keeps the fractional part.
localparam integer AUDIO_RATE = 48000;
localparam integer AUDIO_ACC_WIDTH = $clog2(`PIXEL_CLOCK + AUDIO_RATE);

localparam [AUDIO_ACC_WIDTH-1:0] AUDIO_INC = ((AUDIO_ACC_WIDTH*2)'(AUDIO_RATE) <<< AUDIO_ACC_WIDTH) / `PIXEL_CLOCK;

reg [AUDIO_ACC_WIDTH-1:0] aclk_acc;
reg                       clk_audio;
reg                       aclk_tick;

always @(posedge clk_pixel) begin
    aclk_acc  <= aclk_acc + AUDIO_INC;
    clk_audio <= aclk_acc[AUDIO_ACC_WIDTH-1];                 // msb of the accumulator = 48kHz
    aclk_tick <= (clk_audio != aclk_acc[AUDIO_ACC_WIDTH-1]);  // high the cycle after each edge

    // The sample word must not change on the same clk_pixel edge that toggles
    // clk_audio: the hdmi module latches it on that very edge, so data and
    // clock would race and the captured word could pick up wrong bits, which
    // is audible as noisy samples. Updating one cycle later leaves the word
    // stable for a full audio half period before it is sampled.
    if(aclk_tick) begin
        // --- Stereo Mix (75/25)-------------------------------------------
        // 16-bit signed wires prevent any overflow; the result
        // always fits in 15 bit and is truncated safely on assignment. 
        case (osd_stereo_mix)
            1'b0: begin   // no mix
                mixed_audio_left  <= audio_left;
                mixed_audio_right <= audio_right;
            end
            default: begin  // 75 / 25 blend
                mixed_audio_left  <= (audio_left_s  - (audio_left_s  >>> 2))
                                   + (audio_right_s >>> 2);
                mixed_audio_right <= (audio_right_s - (audio_right_s >>> 2))
                                   + (audio_left_s  >>> 2);
            end
        endcase

        // --- Volume scaling ----------------------------------------
        // mixed_audio_* are reg signed [14:0], so >>> is always
        // arithmetic â€“ no $signed() wrapper required.
        case (osd_volume) 
            3'b100: begin // 100%
                scaled_audio_left  <= mixed_audio_left;
                scaled_audio_right <= mixed_audio_right;
            end
            3'b011: begin // 75%
                scaled_audio_left  <= (mixed_audio_left  >>> 1) + (mixed_audio_left  >>> 2);
                scaled_audio_right <= (mixed_audio_right >>> 1) + (mixed_audio_right >>> 2);
            end
            3'b010: begin // 50%
                scaled_audio_left  <= mixed_audio_left  >>> 1;
                scaled_audio_right <= mixed_audio_right >>> 1;
            end
            3'b001: begin // 25%
                scaled_audio_left  <= mixed_audio_left  >>> 2;
                scaled_audio_right <= mixed_audio_right >>> 2;
            end
            3'b000: begin // Mute
                scaled_audio_left  <= 15'd0;
                scaled_audio_right <= 15'd0;
            end
            default: begin // fallback 50 %
                scaled_audio_left  <= mixed_audio_left  >>> 1;
                scaled_audio_right <= mixed_audio_right >>> 1;
            end
        endcase

        // --- HDMI audio register ----------------------------------
        // Convert signed two's complement at offset binary:
        // flip sign bit (bit 14).  Bit 15 = 0 (15-bit audio in 16-bit slot).
        // Explicit per-element assignment avoids unpacked-array ambiguity.
        audio_reg[0] <= {scaled_audio_left[14],  scaled_audio_left[14:0]};
        audio_reg[1] <= {scaled_audio_right[14], scaled_audio_right[14:0]};	
    end
end
   
wire [2:0] tmds;
wire tmds_clock;

hdmi #(
    .VIDEO_RATE(`PIXEL_CLOCK),
    .AUDIO_RATE(AUDIO_RATE),
    .AUDIO_BIT_WIDTH(16),
    .VENDOR_NAME( { "MiSTle", 16'd0} ),
    .PRODUCT_DESCRIPTION( {"Nanomig", 72'd0} )
) hdmi (
    .clk_pixel_x5(clk_pixel_x5),
    .clk_pixel(clk_pixel),
    .clk_audio(clk_audio),
    .audio_sample_word( audio_reg ),
    .tmds(tmds),
    .tmds_clock(tmds_clock),
    .pal_mode(display_pal),
    .native_timing(native_timing),
    .long_frame(long_frame),
    .screen_mode(osd_video_screen),
    .interlace(interlace),
    .hsync_in(hs_n),
    .vsync_in(vs_n),
    .offset_x(hdmi_offset_x),
    .offset_y(hdmi_offset_y),
    .reset(hdmi_reset_sync[1]),
    .osd_pixel_request(osd_pixel_request),
    .osd_frame_request(osd_frame_request),
    .rgb( { video_red, 2'b00, video_green, 2'b00, video_blue, 2'b00 } )
);

// differential output
ELVDS_OBUF tmds_bufds [3:0] (
        .I({tmds_clock, tmds}),
        .O({tmds_clk_p, tmds_d_p}),
        .OB({tmds_clk_n, tmds_d_n})
);
      
// ========================= Drive Sounds =========================
`ifdef ENABLE_DRIVE_SOUNDS
`ifdef HQ_DRIVE_SOUNDS
drive_sounds_hq drive_sounds_inst (
    .clk     (clk_pixel),
    .aclk_tick (aclk_tick),
	.enable  (osd_drive_sounds),
    //.fdd_led (led[1]),
    .hdd_led (led[2]),
	.fdd_step_n (fdd_step_n),
    .buzzer  (buzzer)
);
`else
drive_sounds_min drive_sounds_inst (
    .clk     (clk_pixel),
    .aclk_tick (aclk_tick),
	.enable  (osd_drive_sounds),
    .hdd_led (led[2]),
	.fdd_step_n (fdd_step_n),
    .buzzer  (buzzer)
);
`endif // HQ_DRIVE_SOUNDS
`endif //  `ifdef ENABLE_DRIVE_SOUNDS
`else // !`ifdef ENABLE_HDMI
`ifdef ENABLE_DRIVE_SOUNDS	   
   $error("Drive sounds are not supported without HDMI");
`endif

`endif // !`ifdef ENABLE_HDMI

`ifdef ENABLE_LCD
/* -------------------- LCD video and audio -------------------- */

assign lcd_dclk = clk_pixel;
`ifdef LCD_HS
assign lcd_hs = hs_n;
`endif
`ifdef LCD_VS
assign lcd_vs = vs_n;
`endif
assign lcd_bl = !nanomig_reset;   // enable display backlight once cpu is out of reset

reg [9:0] hcnt;   // max 1023
reg [9:0] vcnt;   // max 626

// generate the 800x480 pixel display enable signal 
assign lcd_de = (hcnt < 10'd800) && (vcnt < 10'd480);

always @(posedge clk_pixel) begin
   reg       last_vs_n, last_hs_n;

   last_hs_n <= hs_n;

   // rising edge/end of hsync
   if(hs_n && !last_hs_n) begin
      hcnt <= 10'd980;
      last_vs_n <= vs_n;   
      if(vs_n && !last_vs_n) begin
        vcnt <= 10'd946 - { {2{osd_lcd_v_pos[7]}}, osd_lcd_v_pos };
      end else
        vcnt <= vcnt + 10'd1;    
   end else
      hcnt <= hcnt + 10'd1;    
end
   
// expand to rgb888
wire [7:0] lcd_r8 = { video_red,   2'b00 };
wire [7:0] lcd_g8 = { video_green, 2'b00 };
wire [7:0] lcd_b8 = { video_blue,  2'b00 };

// limit rgb888 down to lcd requirements
assign lcd_r = lcd_r8[7:8-`LCD_R];
assign lcd_g = lcd_g8[7:8-`LCD_G];
assign lcd_b = lcd_b8[7:8-`LCD_B];  

`endif //  `ifdef ENABLE_LCD   
   
/* ------------------- audio processing --------------- */

`ifdef ENABLE_PA
// MAX98357A
   
// EN is actually the /SD_MODE of the MAX98357A and driving it high selects
// left channel only. For stereo mixing there would have to be a "large" 
// resistor as a pullup which isn't there on the TN20k

assign pa_en = !nanomig_reset;   // simply enable amplifier with left channel

// latch audio, so it's stable during 48khz transfer
reg [14:0] pa_scaled_audio_left;
reg [14:0] pa_scaled_audio_right;

reg pa_clk_audio;
reg [7:0] aclk_cnt;
always @(posedge clk_28m) begin
    if(aclk_cnt < `PIXEL_CLOCK / (24000*32) / 2 - 1)
        aclk_cnt <= aclk_cnt + 8'd1;
    else begin
        aclk_cnt <= 8'd0;
        pa_clk_audio <= ~pa_clk_audio;

	    // Scale values and Assign scaled values to the HDMI registers
        case (osd_volume) 
            3'b100: begin // 100%
                pa_scaled_audio_left  <= audio_left;
                pa_scaled_audio_right <= audio_right;
            end
            3'b011: begin // 75%
                pa_scaled_audio_left  <= ($signed(audio_left)  >>> 1) + ($signed(audio_left)  >>> 2);
                pa_scaled_audio_right <= ($signed(audio_right) >>> 1) + ($signed(audio_right) >>> 2);
            end
            3'b010: begin // 50%
                pa_scaled_audio_left  <= $signed(audio_left)  >>> 1;
                pa_scaled_audio_right <= $signed(audio_right) >>> 1;
            end
            3'b001: begin // 25%
                pa_scaled_audio_left  <= $signed(audio_left)  >>> 2;
                pa_scaled_audio_right <= $signed(audio_right) >>> 2;
            end
            3'b000: begin // Mute
                pa_scaled_audio_left  <= 15'd0;
                pa_scaled_audio_right <= 15'd0;
            end
            default: begin
                pa_scaled_audio_left  <= $signed(audio_left)  >>> 1;
                pa_scaled_audio_right <= $signed(audio_right) >>> 1;
            end
        endcase
    end
end

// sign expand and add both channels
wire [15:0] audio_mix = { pa_scaled_audio_left[14], pa_scaled_audio_left} + { pa_scaled_audio_right[14], pa_scaled_audio_right };

// shift audio down to reduce amp output volume to a sane range
localparam AUDIO_SHIFT = 3;   
wire [15:0] audio_scaled = { { AUDIO_SHIFT+1{audio_mix[15]}}, audio_mix[14:AUDIO_SHIFT] };   

// count 32 bits, 16 left and 16 right channel. MAX samples
// on rising edge
reg [15:0] audio;
reg [4:0] audio_bit_cnt;
always @(posedge pa_clk_audio) begin
   if(nanomig_reset) audio_bit_cnt <= 5'd0;
   else              audio_bit_cnt <= audio_bit_cnt + 5'd1;

   // latch data so it's stable during transmission
   if(audio_bit_cnt == 5'd31)
	 audio <= audio_scaled;
end

// generate i2s signals
assign hp_bck = !pa_clk_audio;
assign hp_ws = nanomig_reset?1'b0:audio_bit_cnt[4];
assign hp_din = nanomig_reset?1'b0:audio[15-audio_bit_cnt[3:0]];
`endif
   
endmodule

// To match emacs with gw_ide default
// Local Variables:
// tab-width: 4
// End:
`default_nettype wire
