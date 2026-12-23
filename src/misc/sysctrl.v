/*
    sysctrl.v

    generic system control interface from/via the MCU

    TODO: This is currently very core specific. This needs to be
    generic for all cores.
*/

module sysctrl #(
  parameter AGA = 0
) (
  input		    clk,
  input		    reset,

  input		    data_in_strobe,
  input		    data_in_start,
  input [7:0]	    data_in,
  output reg [7:0]  data_out,

  // interrupt interface
  output	    int_out_n,
  input [7:0]	    int_in,
  output reg [7:0]  int_ack,

  input [1:0]	    buttons, // S0 and S1 buttons on Tang Nano 20k

  output reg [1:0]  leds, // two leds can be controlled from the MCU
  output reg [23:0] color, // a 24bit BRG color to e.g. be used to drive the ws2812

  output reg	    jtagsel, // FPGA Companion requests activation of JTAG

`ifdef ENABLE_AT_MODEM
  // IO port interface (serial port / virtual AT modem)
  input [31:0]	    port_status, // status bits to report additional info about the port
  input [7:0]	    port_out_available, // number of bytes available for transmission to MCU
  output reg	    port_out_strobe,
  input [7:0]	    port_out_data,
  input [7:0]	    port_in_available, // number of unused bytes in the input buffer
  output reg	    port_in_strobe,
  output reg [7:0]  port_in_data,
`endif

`ifdef ENABLE_RTC
  output reg [11:0] rtc, // toggle bit, 3 bit index, 8 bit data
`endif

  // values that can be configured by the user
  output	    system_reset,
  output reg [1:0]  system_floppy_drives,
  output reg	    system_floppy_wrprot,
  output reg	    system_floppy_turbo,
  output reg [1:0]  system_cpu,
  output reg	    system_cpu32,     // 68020 with full 32 bit address bus (Zorro III)
  output reg [2:0]  system_chipset,
  output reg	    system_video_mode,
  output reg [1:0]  system_video_screen,
  output reg	    system_ide_enable,
  output reg [1:0]  system_video_filter,
  output reg [1:0]  system_video_scanlines,
  output reg [1:0]  system_chipmem,
  output reg [1:0]  system_slowmem,
  output reg [1:0]  system_fastmem,
  output reg [2:0]  system_turbo,
  output reg	    system_joy_swap,
  output reg [2:0]  system_volume,
  output reg	    system_stereo_mix,
  output reg [1:0]  system_kickstart,
  output reg 		system_drive_sounds,
  output reg [7:0]  system_lcd_v_pos
);

reg [3:0] state;
reg [7:0] command;
reg [7:0] id;

// reverse data byte for rgb
wire [7:0] data_in_rev = { data_in[0], data_in[1], data_in[2], data_in[3],
                           data_in[4], data_in[5], data_in[6], data_in[7] };

reg coldboot = 1'b1;
reg sys_int = 1'b1;

// registers to report button interrupts
reg [1:0] buttonsD, buttonsD2;
reg	  buttons_irq_enable;

// the system control interrupt or any other interrupt (e,g sdc, hid, ...)
// activates the interrupt line to the MCU by pulling it low
assign int_out_n = (int_in != 8'h00 || sys_int)?1'b0:1'b1;

// by default system is in reset
reg main_reset = 1'b1;
assign system_reset = main_reset;

reg [26:0] main_reset_timeout; // 84,000,000 cycles fits in 27 bits

// include the menu rom derived from amiga.xml
reg [11:0] menu_rom_addr;
reg  [7:0] menu_rom_data;

// fallback for unknown length, should be removed one day
`ifndef XML_GZIP_LEN
 `define XML_GZIP_LEN 1536
`endif
   
reg [7:0] amiga_xml[`XML_GZIP_LEN];
`ifndef AMIGA_XML_HEX
 `define AMIGA_XML_HEX "amiga_xml.hex"
`endif
initial $readmemh(`AMIGA_XML_HEX, amiga_xml);

`ifdef ENABLE_RTC
reg [7:0] rtc_cmd;
`endif

`ifdef ENABLE_AT_MODEM
reg       port_out_availableD;
reg [7:0] port_cmd;
reg [7:0] port_index;
`endif

always @(posedge clk)
     menu_rom_data <= amiga_xml[menu_rom_addr];

// process mouse events
always @(posedge clk) begin
   if(reset) begin
      state <= 4'd0;
      leds <= 2'b00;        // after reset leds are off
      color <= 24'h000000;  // color black -> rgb led off

      // stay in reset for about 3 seconds or until MCU releases reset
      main_reset <= 1'b1;
      main_reset_timeout <= 27'd84_000_000;

      buttons_irq_enable <= 1'b1;  // allow buttons irq
      int_ack <= 8'h00;
      coldboot <= 1'b1;      // reset is actually the power-on-reset
      sys_int <= 1'b1;       // coldboot interrupt
      jtagsel <= 1'b0;
`ifdef ENABLE_RTC
      rtc <= 12'h000;
`endif
`ifdef ENABLE_AT_MODEM
      port_out_strobe <= 1'b0;
      port_in_strobe <= 1'b0;
`endif

      // OSD value defaults. These should be sane defaults, but the MCU
      // will very likely override these early
      system_floppy_drives <= 2'd0;
      system_floppy_turbo <= 1'b1;
      system_floppy_wrprot <= 1'b1;
      system_cpu <= 2'b11;
      system_cpu32 <= 1'b0;
      system_chipset <= AGA ? 3'd6 : 3'd2;
      system_video_mode <= 1'b0;
      system_video_screen <= 2'd0;
      system_video_filter <= 2'd0;
      system_video_scanlines <= 2'd0;
      system_chipmem <= AGA ? 2'd2 : 2'd0;
      system_slowmem <= 2'd1;
      system_fastmem <= 2'd0;
      system_turbo <= 3'b011;
      system_ide_enable <= 1'b0;
      system_joy_swap <= 1'b1;
      system_volume <= 3'b010;
	  system_stereo_mix <= 1'b1;
      system_kickstart <= 2'b01;
	  system_drive_sounds <= 1'b0;
   end
   else
   begin // if (reset)
      //  bring button state into local clock domain
      buttonsD <= buttons;
      buttonsD2 <= buttonsD;

      // release main reset after timeout
      if(main_reset_timeout) begin
	 main_reset_timeout <= main_reset_timeout - 27'd1;

	 if(main_reset_timeout == 27'd1) begin
	    main_reset <= 1'b0;

	    // BRG LED yellow if no MCU has responded
	    color <= 24'h000202;
	 end
      end

      int_ack <= 8'h00;

      // iack bit 0 acknowledges the coldboot notification
      if(int_ack[0]) sys_int <= 1'b0;

`ifdef ENABLE_AT_MODEM
      port_out_strobe <= 1'b0;
      port_in_strobe <= 1'b0;

      // (further) data has just become available, so raise interrupt
      port_out_availableD <= (port_out_available != 8'd0);
      if(port_out_available != 8'd0 && !port_out_availableD)
	sys_int <= 1'b1;
`endif

      // monitor buttons for changes and raise interrupt
      if(buttons_irq_enable) begin
        if(buttonsD2 != buttonsD) begin
            // irq_enable prevents further interrupts until
            // the button state has actually been read by the MCU
            sys_int <= 1'b1;
            buttons_irq_enable <= 1'b0;
        end
      end

      if(data_in_strobe) begin
        if(data_in_start) begin
            state <= 4'd0;
            command <= data_in;
	    menu_rom_addr <= 12'h000;
            data_out <= 8'h00;
        end else begin
            if(state != 4'd15) state <= state + 4'd1;

            // CMD 0: status data
            if(command == 8'd0) begin
                // return some pattern that would not appear randomly
	        // on e.g. an unprogrammed device
                if(state == 4'd0) data_out <= 8'h5c;   // \ magic marker to identify a valid
                if(state == 4'd1) data_out <= 8'h42;   // / FPGA core
                if(state == 4'd2) data_out <= 8'h00;   // core id 0 = Generic core
            end

            // CMD 1: there are two MCU controlled LEDs
            if(command == 8'd1) begin
                if(state == 4'd0) leds <= data_in[1:0];
            end

            // CMD 2: a 24 color value to be mapped e.g. onto the ws2812
            if(command == 8'd2) begin
                if(state == 4'd0) color[15: 8] <= data_in_rev;
                if(state == 4'd1) color[ 7: 0] <= data_in_rev;
                if(state == 4'd2) color[23:16] <= data_in_rev;
            end

            // CMD 3: return button state
            if(command == 8'd3) begin
               data_out <= { 6'b000000, buttons };;
	       // re-enable interrupt once state has been read
               buttons_irq_enable <= 1'b1;
            end

            // CMD 4: config values (e.g. set by user via OSD)
            if(command == 8'd4) begin
               // second byte can be any character which identifies the variable to set
               if(state == 4'd0) id <= data_in;

	       // Amiga/Nanomig specific control values
                if(state == 4'd1) begin
                   // Value "R": reset(1) or run(0)
                   if(id == "R") begin
		      main_reset <= data_in[0];
		      // cancel out-timeout if MCU is active
		      main_reset_timeout <= 27'd0;
		   end

		   // Value "D": 1(0) to 4(3) floppy drives
		   if(id == "D") system_floppy_drives <= data_in[1:0];
		   // Value "S": normal(0) or turbo(1) floppy
		   if(id == "S") system_floppy_turbo <= data_in[0];
		   // Value "P": write enabled(0) or write protected(1) floppy
		   if(id == "P") system_floppy_wrprot <= data_in[0];
		   // Value "C": chipset OCS-A500(0), OCS-A1000(1), ECS(2) or AGA(3)
		   if(id == "C") system_chipset <= (AGA && data_in[1:0] == 2'd3) ? 3'd6 : {1'b0, data_in[1:0]};
		   // Value "T": CPU 68000(0), 68010(1), 68020(2) (24 bit, EC020) or 68020(3) (32 bit)
		   if(id == "T") begin
		      system_cpu <= data_in[1:0] == 2'b10 ? 2'b11 : data_in[1:0];
		      system_cpu32 <= data_in[1:0] == 2'b11;
		   end
		   // Value "F": video filter none(0), h(1), v(2) or h+v(3)
		   if(id == "F") system_video_filter <= data_in[1:0];
		   // Value "V": PAL(0) or NTSC(1) video
		   if(id == "V") system_video_mode <= data_in[0];
		   // Value "W": standard(0), overscan(1) or wide screen(2) video
		   if(id == "W") system_video_screen <= data_in[1:0];
		   // Value "L": Scanlines off(0) or on(1)
		   if(id == "L") system_video_scanlines <= data_in[1:0];
		   // Value "Y": Chipmem 512k(0), 1M(1), 1.5M(2) or 2M(2)
		   if(id == "Y") system_chipmem <= data_in[1:0];
		   // Value "X": Slowmem none(0), 512k(1), 1M(2) or 1.5M(3)
		   if(id == "X") system_slowmem <= data_in[1:0];
		   // Value "Q": Fastmem none(0), 2M(1), 4M(2) or 8M(3)
		   if(id == "Q") system_fastmem <= data_in[1:0];
		   // Value "Z": Turbo mode none(0), chip(1), turbo(2), both(3)
		   if(id == "Z") system_turbo[1:0] <= data_in[1:0];
		   // Value "U": Turbo data off(0), on(1)
		   if(id == "U") system_turbo[2] <= data_in[0];
		   // Value "I": IDE disabled(0) or enabled(1)
		   if(id == "I") system_ide_enable <= data_in[0];
		   // value "J": Swap Joyst off(0) on(1)
		   if(id == "J") system_joy_swap <= data_in[0];
		   // Value "A": Volume Mute(0), 25%(1), 50%(2), 75%(3), 100%(4)
		   if(id == "A") system_volume <= data_in[2:0];
		   // value "M": Stereo Mix disabled(0) or enabled(1)
		   if(id == "M") system_stereo_mix <= data_in[0];
           // Value "K": Kickstart 1.3(0), 3.1(1), 3.2(2)
		   if(id == "K") system_kickstart <= data_in[1:0];
           // Value "E": Drive Sounds disabled(0) or enabled(1)
		   if(id == "E") system_drive_sounds <= data_in[0];
		   // value "B": lcd vertical position (used in lcd variant, only)
		   if(id == "B") system_lcd_v_pos <= data_in;
                end
            end

            // CMD 5: interrupt control
            if(command == 8'd5) begin
                // second byte acknowleges the interrupts
                if(state == 4'd0) int_ack <= data_in;

	        // interrupt[0] notifies the MCU of a FPGA cold boot e.g. if
                // the FPGA has been loaded via USB
                data_out <= { int_in[7:1], sys_int };
            end

            // CMD 6: read system interrupt source
            if(command == 8'd6) begin
                // bit[0]: coldboot flag
	        // bit[1]: port data is available
	        // bit[2]: buttons state change has been detected
`ifdef ENABLE_AT_MODEM
                data_out <= { 5'b0000, !buttons_irq_enable, (port_out_available != 8'd0), coldboot };
`else
                data_out <= { 5'b0000, !buttons_irq_enable, 1'b0, coldboot };
`endif
                // reading the interrupt source acknowledges the coldboot notification
                if(state == 4'd0) coldboot <= 1'b0;
            end

`ifdef ENABLE_AT_MODEM
	    // CMD 7: port command (e.g. rs232)
            if(command == 8'd7) begin

	       // the first two bytes of a port command always have the same meaning ...
               if(state == 4'd0) begin
		  // first byte is the subcommand
		  port_cmd <= data_in;
		  // return the number of ports implemented in this core
		  data_out <= 8'd1;
	       end else if(state == 4'd1) begin
		  // second byte is the port index (if several ports are supported)
		  port_index <= data_in;
		  // return port type (currently supports only 0=serial)
		  data_out <= 8'd0;
	       end else begin
		  // ... further bytes are subcommand specific

		  // port subcommand 0: get status
		  if(port_cmd == 8'd0 && port_index == 8'd0) begin
		     if(state == 4'd2)       data_out <= port_out_available;
		     else if(state == 4'd3)  data_out <= port_in_available;
		     // port status for type 0 (serial) is still close to the format
		     // that was introduced with the first MiST
		     else if(state == 4'd4)  data_out <= port_status[31:24];  // bitrate[7:0]
		     else if(state == 4'd5)  data_out <= port_status[23:16];  // bitrate[15:8]
		     else if(state == 4'd6)  data_out <= port_status[15:8];   // bitrate[23:16]
		     else if(state == 4'd7)  data_out <= port_status[7:0];    // databits, parity and stopbits
		     else                    data_out <= 8'h00;
		  end
		  
		  // port subcommand 1: read port data
		  else if(port_cmd == 8'd1 && port_index == 8'd0) begin
		     data_out <= port_out_data;

		     // reading the byte ack's the mfp's fifo. Since the
		     // data arrives with one byte delay at the MCU we need
		     // to make sure that the last read will not trigger
		     // another fifo read. The MCU will thus not set bit[0] for
		     // the last read to suppress the fifo read
		     port_out_strobe <= data_in[0];
		  end
		  
		  // port subcommand 2: write port data
		  else if(port_cmd == 8'd2 && port_index == 8'd0) begin
		     port_in_data <= data_in;
		     port_in_strobe <= 1'b1;
		  end
		  
	       end
            end // if (command == 8'd7)
`endif

            // CMD 8: read (menu) config
            if(command == 8'd8) begin
	       data_out <= menu_rom_data;
	       menu_rom_addr <= menu_rom_addr + 12'd1;
	    end

            // CMD 9: jtagsel
            if(command == 8'd9) begin
               if(state == 4'd0) jtagsel <= data_in[0];
	    end

`ifdef ENABLE_RTC
            // CMD 10: RTC
            if(command == 8'd10) begin
               if(state == 4'd0) begin
                  // first byte is the subcommand
                  rtc_cmd <= data_in;
               end else begin
                  // ... further bytes are subcommand specific
                  // subcommand 0: set time
                  if(rtc_cmd == 8'd0) begin
		     // byte 1 is the flags field (data source, dst), currently unused
                     if(state >= 4'd2) begin
			static logic [2:0] rtc_index = state-3'd2;
			rtc <= { !rtc[11], rtc_index, data_in };
		     end
		  end
	       end
	    end
`endif
         end
      end
   end
end

endmodule
