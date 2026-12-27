// nanomig.v

// turbo mode
// cpu and dma use different slots
//   copper and other dma runs on hpos[0] == 1
//   cpu runs in hpos[0] == 0
// -> run cpu on unused hpos[0] == 1 for turbo
module nanomig (
   input	 clk_sys,
   input	 reset,
   input	 por,

   output	 clk7_en,
   output	 clk7n_en,

   output	 cpu_nrst_out,

   // misc
   output	 pwr_led,
   output	 fdd_led,
   output	 fdd_step_n,

   // video
   output	 hs,		 // horizontal sync
   output	 vs,		 // vertical sync
   output [3:0]	 r,
   output [3:0]	 g,
   output [3:0]	 b,
   output wire   display_pal,
   output wire [31:0] native_timing,
   output wire   long_frame,
   output wire   interlace,

   input [7:0]	 memory_config,
   input [2:0]	 fastram_config,
   input [1:0]	 cpu_config,
   input [5:0]	 chipset_config,
   input [3:0]	 floppy_config,
   input [3:0]	 video_config,
`ifdef ENABLE_TURBO
   input [2:0]	 turbo_config,
`endif
`ifdef ENABLE_IDE
   input [5:0]	 ide_config,
   output	 hdd_led,
`endif
		
   output [14:0] audio_left,	 // left DAC data
   output [14:0] audio_right,	 // right DAC data

   // mouse and keyboard
   input [2:0]	 mouse_buttons,	 // mouse buttons
   input	 kbd_mouse_level,
   input [1:0]	 kbd_mouse_type,
   input [7:0]	 kbd_mouse_data,
   input [7:0]	 joystick0,
   input [7:0]	 joystick1,

   // explicit ACK after consuming keyboard event
   output	 keyboard_ack,

   // UART/RS232 for e.g. DiagROM or MIDI
   output	 uart_tx,
   input	 uart_rx,

`ifdef ENABLE_AT_MODEM
   // serial port as byte stream to/from the MCU (virtual AT modem of the
   // FPGA Companion). Replaces the uart_rx pin.
   output [31:0] serial_status,
   output [7:0]	 serial_tx_available,
   input	 serial_tx_strobe,
   output [7:0]	 serial_tx_data,
   output [7:0]	 serial_rx_available,
   input	 serial_rx_strobe,
   input [7:0]	 serial_rx_data,
`endif

`ifdef ENABLE_RTC
   // RTC time information as e.g. received via NTP
   input [11:0]	 rtc,
`endif

   // Interface MiSTeryNano sd card interface. This very simple connection allows the core
   // to request sectors from within a OSD selected image file
   input [7:0]	 sdc_img_mounted,
   input [63:0]	 sdc_img_size,
   output [7:0]	 sdc_rd,
   output [7:0]	 sdc_wr,
   output [31:0] sdc_sector,
   input	 sdc_busy,
   input	 sdc_done,
   input	 sdc_byte_in_strobe,
   input [8:0]	 sdc_byte_addr,
   input [7:0]	 sdc_byte_in_data,
   output [7:0]	 sdc_byte_out_data,
		
   // (s)ram interface
   output [15:0] ram_data,	 // sram data bus
   input [15:0]	 ramdata_in,	 // sram data bus in
   input [47:0]	 chip48,	 // big chip read
   output	 refresh,	 // ram refresh cycle
   output [23:1] ram_address,	 // sram address bus
   output	 _ram_bhe,	 // sram upper byte select
   output	 _ram_ble,	 // sram lower byte select
   output	 _ram_we,	 // sram write enable
   output	 _ram_oe,	 // sram output enable

   output	 fastram_sel,
   output [23:1] fastram_addr,
   output	 fastram_lds,
   output	 fastram_uds,
   input [15:0]	 fastram_dout,
   input [47:0]	 fastram_dout48, // upper 48 bits of a 64 bit aligned read (cache line fill)
   output [15:0] fastram_din,
   output	 fastram_wr,
   input	 fastram_ready
`ifdef QSPI_KICKSTART
   // The kickstart has no copy in the sdram, it's read from the spi flash
   // (misc/flash_qspi.v) through this port.
 `ifdef ENABLE_CACHE
   // kick_req toggles for each read of a line of four words at kick_addr,
   // the offset in the 512k rom. kick_ack follows kick_req once kick_data
   // holds the line (first word in [63:48]).
   ,output	 kick_req,
   output [18:3] kick_addr,
   input [63:0]	 kick_data,
   input	 kick_ack,

   // reads that don't go through the cache are single words. kick_bus_req is
   // high while the cpu wants the one at kick_bus_addr, kick_bus_rdy that
   // kick_bus_data will be there in time for the bus cycle.
   output reg	 kick_bus_req,
   output [18:1] kick_bus_addr,
   input [15:0]	 kick_bus_data,
   input	 kick_bus_rdy
 `else
   // Without a cache the 68000 reads each word right when it needs it. This
   // is its bus, kick_sel tells that the address is in the kickstart. The
   // word is there in time for a bus cycle without wait states.
   ,output	 kick_sel,
   output [18:1] kick_addr,
   output	 kick_as_n,
   output	 kick_rw,
   input [15:0]	 kick_data
 `endif
`endif
); 
`ifdef QSPI_KICKSTART
 `ifndef ENABLE_CACHE
  `ifdef ENABLE_TG68K
   `error "QSPI_KICKSTART with the tg68k needs the cpu cache (ENABLE_CACHE)"
  `endif
  `ifdef ENABLE_TURBO
   `error "QSPI_KICKSTART without the cpu cache can't be used with ENABLE_TURBO"
  `endif
  `define QSPI_KICKSTART_68K
 `endif
`endif
`ifndef GATEMATE
 `ifndef LATTICE
  `default_nettype none
 `endif
`endif
   
wire cpu_rst;
wire [15:0] ram_din;

reg reset_d;
always @(posedge clk_sys, posedge reset) begin
        reg [7:0] reset_s;
        reg rs;

        if(reset) begin
            reset_s <= 8'd1;
            reset_d <= 1'b1;
        end else begin
                reset_s <= reset_s << 1;
                rs <= |reset_s;
                reset_d <= rs;
        end
end

//// amiga clocks ////
wire       c1;
wire       c3;
wire       cck;
wire [9:0] eclk;
   
amiga_clk amiga_clk
(
        .clk_28   ( clk_sys    ), // input  clock c1 ( 28.687500MHz)
        .clk7_en  ( clk7_en    ), // output clock 7 enable (on 28MHz clock domain)
        .clk7n_en ( clk7n_en   ), // 7MHz negedge output clock enable (on 28MHz clock domain)
        .c1       ( c1         ), // clk28m clock domain signal synchronous with clk signal
        .c3       ( c3         ), // clk28m clock domain signal synchronous with clk signal delayed by 90 degrees
        .cck      ( cck        ), // colour clock output (3.54 MHz)
        .eclk     ( eclk       ), // 0.709379 MHz clock enable output (clk domain pulse)
        .reset_n  ( ~por       )
);

// cpu_ph1 and cpu_ph2 are derived from a 114Mhz clock in original
// minimig aga. Current setting is taken from simulation:
// cpu_ph1 is valid before clk7_en and cpu_ph2 is after clk7_en
// so order is: cpu_ph1, clk7_en, cpu_ph2, clk7n_en
reg cpu_ph1, cpu_ph2, cpu_sync;

// == Timing model
//
// signal   | cycle
// -------------------
// c1       | 0 1 1 0
// c3       | 0 0 1 1
// -------------------
// clk7_en  | 1 0 0 0
// clk7n_en | 0 0 1 0
// cpu_ph1  | 0 0 0 1
// cpu_ph2  | 0 1 0 0
// -------------------
//             ^
//             |--- SDRAM cycle starts somewhere in the middle
//

// set cpu_sync to 1 on ph2 to
// ensure the cycle starts with ph1
always @(posedge clk_sys) begin
   if (~cpu_rst)
      cpu_sync <= 1'b0;
   else if (c1 && c3)
      cpu_sync <= 1'b1;
end

always @(*) begin
   if (~cpu_rst) begin
      cpu_ph1 = 1'b0;
      cpu_ph2 = 1'b0;
   end else begin
      cpu_ph1 = !c1 &&  c3 && cpu_sync;
      cpu_ph2 =  c1 && !c3 && cpu_sync;
   end
end

wire  [1:0] cpu_state;
wire        cpu_clkena;
wire  [3:0] cpu_cacr;
wire [31:0] cpu_nmi_addr;

wire  [2:0] chip_ipl;
wire        chip_dtack;
wire        chip_as;
wire        chip_rdreq;
wire        chip_uds;
wire        chip_lds;
wire        chip_rw;
wire [15:0] chip_dout;
wire [15:0] chip_din;
wire [23:1] chip_addr;

wire	    ovl;
   
wire [1:0] cpucfg = cpu_config; // CPU-Type: 00 = 68000, 01 = 68010, 11 = 68020
wire [1:0] chipram_config = memory_config[1:0];
`ifndef ENABLE_RAM32
// steal 1.5MiB SlowRAM when FastRAM is set to 2'b11
wire [1:0] slowram_config = (fastram_config[1:0] != 2'b11 ? memory_config[3:2] : 2'b00);
`else
wire [1:0] slowram_config = memory_config[3:2];
`endif

`ifndef ENABLE_TURBO
wire [2:0] turbo_config = 3'b000;
`endif   
   
// cache bits: data, kick, chip
wire [2:0] turbocfg = turbo_config & { 1'b1, 1'b1, ~ovl };  // turbo data, turbo kick, turbo chip when no overlay

wire	   pwr_led_bright;

`ifndef VERILATOR
// make the power led actually dim like on a real amiga
reg [1:0]  pwr_led_cnt;

assign pwr_led = pwr_led_bright?1'b1:!pwr_led_cnt;
   
always @(negedge clk_sys)
  pwr_led_cnt <= pwr_led_cnt + 2'd1;
`else
assign pwr_led = pwr_led_bright;
`endif

// -------------- fast(er) ram interface used in turbo mode --------------

// This implements a direct path for the CPU to access ram. This can be used
// whenever the RAM is unused by the chipset itself (DMA) to give the CPU
// faster access than usual. With the tg68k this can be used to speed up
// the system significantly. Since Kickstart is also stored in ram, this also
// speeds up kickstart rom access.

wire [15:0] ram_dout;
wire [28:1] ram_addr;
wire        ram_sel;
wire        ram_lds;
wire        ram_uds;

// ram_ready finally is the clkena for the tg68k
`ifdef ENABLE_CACHE
// ram_ready follows the cache acknowledge level directly instead of being
// re-registered: cache_cs drops in the same cycle (see cache_cs below), which
// makes the cache clear its ack, so this stays a single cycle pulse but
// arrives one clock earlier - on every single cpu memory access.
reg  ram_write_ready;   // write accepted into the write buffer
wire ram_ready = cache_ack | ram_write_ready;
`else
// cpu_ph1 is just before clk7_en, so this is
// the very last moment we can receive ACK from SDRAM;
// if it didn't happen then it means our request
// didn't go through and we need to retry in the next cycle
reg fastram_ready_d;
wire ram_ready = cpu_ph1 && (fastram_ready != fastram_ready_d);
`endif

`ifndef ENABLE_CACHE
// avoid selecting fastram when we didn't handle
// ready signal yet (shouldn't happen but just
// in case, it's better to keep it)
assign fastram_sel = ram_sel && (fastram_ready == fastram_ready_d);

always @(posedge clk_sys) begin
  if (!cpu_rst || cpu_ph1)
    fastram_ready_d <= fastram_ready;
end
`endif

cpu_wrapper cpu_wrapper
(
	.reset        (cpu_rst         ),
	.reset_out    (cpu_nrst_out    ),

	.clk          (clk_sys         ),
	.ph1          (cpu_ph1         ),
	.ph2          (cpu_ph2         ),

	.chip_addr    (chip_addr       ),
	.chip_dout    (chip_dout       ),
	.chip_din     (chip_din        ),
	.chip_as      (chip_as         ),
	.chip_rdreq   (chip_rdreq      ),
	.chip_uds     (chip_uds        ),
	.chip_lds     (chip_lds        ),
	.chip_rw      (chip_rw         ),
	.chip_dtack   (chip_dtack      ),
	.chip_ipl     (chip_ipl        ),

	.cpucfg       (cpucfg          ),
	.turbocfg     (turbocfg        ),
	.fastramcfg   (fastram_config  ),
	.chipramcfg   (chipram_config  ),
	.slowramcfg   (slowram_config  ),
	.bootrom      (1'b0            ),

	.ramreq       (ram_sel         ),
	.ramaddr      (ram_addr        ),
	.ramlds       (ram_lds         ),
	.ramuds       (ram_uds         ),
	.ramdout      (ram_dout        ),
	.ramdin       (ram_din         ),
	.ramready     (ram_ready       ),
	.ramshared    (                ),

	//custom CPU signals
	.cpustate     (cpu_state       ),
	.cpu_clkena   (cpu_clkena      ),
	.cacr         (cpu_cacr        ),
	.nmi_addr     (cpu_nmi_addr    )
);

`ifdef ENABLE_CACHE
// ----------------------- cpu cache (MiSTer cpu_cache_new) -----------------------
// The cache sits between the cpu's direct ram path and the sdram. Reads are
// served from the cache on a hit, a miss fetches a full 64 bit line from the
// sdram (critical word first). Writes are write-through with a one entry
// write buffer, the cpu is acknowledged as soon as the cache accepted the
// write. All chip bus writes (cpu or dma) are snooped to keep cached
// chip ram / kickstart data coherent.
// A chip bus write updates memory behind the cache's back (blitter, copper,
// disk dma or - with the data cache disabled - the cpu itself). Pulse the
// snoop port at the start of every such write; address and data stay valid
// for the whole 7MHz bus cycle, which covers the three clk_sys cycles the
// snoop state machine needs to look up and update the cached copy.
`ifdef CHIPRAM_CACHE
// Chip bus writes have to reach the cache or freshly loaded code keeps
// executing from stale cache lines. Two problems have to be solved:
//   - the write strobe is only asserted for about two of the four clocks of a
//     7MHz bus cycle, while the cache samples the snoop address and data three
//     clocks after being told about the write, so the live bus signals would
//     hand it the following access instead,
//   - the cache needs three clocks per snoop while the chip bus can deliver a
//     write every four, so a write arriving while the snoop machine is still
//     busy would be dropped silently.
// Writes are therefore queued and handed over at a fixed one-per-four-clocks
// pace, with address, data and byte selects held stable until the cache has
// consumed them.
reg         ram_we_n_d;
reg  [22:1] snoop_adr_r;
reg  [15:0] snoop_dat_r;
reg  [1:0]  snoop_bs_r;
reg         snoop_act;

// two entries are enough: the chip bus delivers a write at most every four
// clocks and one is handed over every four, so the queue only has to absorb
// the case where a write arrives while the previous one is still being passed
reg  [22:1] sq_adr [0:1];
reg  [15:0] sq_dat [0:1];
reg  [1:0]  sq_bs  [0:1];
reg  [1:0]  sq_wr, sq_rd;
reg  [1:0]  sq_pace;
wire        sq_empty = (sq_wr == sq_rd);
wire        sq_full  = ((sq_wr - sq_rd) == 2'd2);
wire        sq_push  = ram_we_n_d && !_ram_we;

always @(posedge clk_sys) begin
  ram_we_n_d <= _ram_we;
  snoop_act  <= 1'b0;

  if(sq_push && !sq_full) begin
    sq_adr[sq_wr[0]] <= ram_address[22:1];
    sq_dat[sq_wr[0]] <= ram_data;
    sq_bs [sq_wr[0]] <= {~_ram_bhe, ~_ram_ble};
    sq_wr              <= sq_wr + 2'd1;
  end

  if(sq_pace != 2'd0)
    sq_pace <= sq_pace - 2'd1;
  else if(!sq_empty) begin
    snoop_adr_r <= sq_adr[sq_rd[0]];
    snoop_dat_r <= sq_dat[sq_rd[0]];
    snoop_bs_r  <= sq_bs [sq_rd[0]];
    snoop_act   <= 1'b1;
    sq_rd       <= sq_rd + 2'd1;
    sq_pace     <= 2'd3;
  end

  if(!cpu_rst) begin
    sq_wr   <= 2'd0;
    sq_rd   <= 2'd0;
    sq_pace <= 2'd0;
  end
end

`else
wire        snoop_act   = 1'b0;   // nothing cached that the chip bus can modify
wire [22:1] snoop_adr_r = 22'd0;
wire [15:0] snoop_dat_r = 16'd0;
wire [1:0]  snoop_bs_r  = 2'd0;
`endif

wire        cache_ack;
wire        cache_wb_en;
wire        cache_req;
wire [15:0] cache_dat_r;
// The TG68K starts its next bus cycle right after clkena without dropping
// its request, but the cache needs to see its cpu_cs deasserted after every
// acknowledged access. Blanking it during the ready cycle itself (instead of
// the cycle after, as an extra register did) saves one clock on every single
// cpu memory access - the same trick minimig uses on mister.
wire        cache_cs = ram_sel & ~ram_ready;
reg         cache_fill_ack;
reg  [15:0] cache_fill_dat;

`ifdef ENABLE_RAM32
// We need to extend address width for devices with more than
// 8MiB SDRAM to make 8MiB FastRAM work properly.
localparam CACHE_ADDR_WIDTH = 24;
`else
localparam CACHE_ADDR_WIDTH = 23;
`endif

cpu_cache_new #(
  .ADDR_WIDTH(CACHE_ADDR_WIDTH)
) cpu_cache (
  .clk            (clk_sys),
  .rst            (!cpu_rst),
  .cpu_cache_ctrl (cpu_cacr),
  .cache_inhibit  (1'b0),
  .cpu_cs         (cache_cs),
  .cpu_adr        (ram_addr[CACHE_ADDR_WIDTH-1:1]),
  .cpu_bs         ({~ram_uds, ~ram_lds}),
  .cpu_we         (cpu_state == 2'd3),
  .cpu_ir         (cpu_state == 2'd0),
  .cpu_dr         (cpu_state == 2'd2),
  .cpu_dat_w      (ram_din),
  .cpu_dat_r      (cache_dat_r),
  .cpu_ack        (cache_ack),
  .wb_en          (cache_wb_en),
  .sdr_dat_r      (cache_fill_dat),
  .sdr_read_req   (cache_req),
  .sdr_read_ack   (cache_fill_ack),
  .snoop_act      (snoop_act),
  .snoop_adr      ({{(CACHE_ADDR_WIDTH-23){1'b0}}, snoop_adr_r}),
  .snoop_dat_w    (snoop_dat_r),
  .snoop_bs       (snoop_bs_r)
);

// line fill / write buffer sequencer driving the sdram's second port
reg  [1:0]  fill_state;     // 0 idle, 1 line read issued, 2 delivering words
reg  [63:0] fill_line;      // w0..w3 of the aligned 64 bit line
reg  [1:0]  fill_idx;       // requested (critical) word index
reg  [1:0]  fill_cnt;
reg         wbuf_pending;   // a write is in flight on the sdram port
reg         write_acked;
reg         wb_req;         // latched pending cache write
reg         wb_en_d;        // wb_en edge detect
reg         wr_lock;        // ack delivered, waiting for the cpu to consume it    // current cpu write has been acknowledged
reg         cache_ack_d;
reg         fastram_sel_r;
reg         fastram_wr_r;
reg  [CACHE_ADDR_WIDTH-1:1] fastram_addr_r;
reg  [15:0] fastram_din_r;
reg         fastram_lds_r;
reg         fastram_uds_r;
reg         fastram_ready_d;  // previous state of the port 2 ack toggle
wire        fastram_done = (fastram_ready != fastram_ready_d);
wire [1:0]  fill_word = fill_idx + fill_cnt;

`ifdef QSPI_KICKSTART
// ------------------ kickstart reads from the spi flash ------------------
// The kickstart isn't copied into the sdram, the cpu reads it from the
// flash. There are two ways it does that, never at the same time as both
// serve the cpu's current access:
//  - line fills of the cpu cache, for the kickstart at $780000 on the cpu's
//    ram path (turbo kick, see cpu_wrapper.v)
//  - reads on the chip bus: the overlay at $000000 after reset, all reads
//    without turbo kick, the data reads without turbo data. These are single
//    words. They are asked for as soon as the cpu wants them, before the bus
//    cycle starts, so the word mostly is there without a wait state. If not,
//    the bus cycle waits (minimig's nrdy, as for a slow device). The word
//    takes the place of the sdram data.
// The line fills read a line of four words, and the line read last is kept.
// This spares most flash reads while the cache is off (e.g. at boot, before
// kickstart enables it): every instruction fetch is then a line fill of its
// own, and most of them are from the line fetched just before.
reg  [18:3] kick_line_addr;       // the line in kick_data, which stays until the next kick_ack
reg         kick_line_valid;
reg         kick_req_r = 1'b0;
reg  [18:3] kick_addr_r;
reg         kick_ack_d;
wire        kick_busy = (kick_ack != kick_req_r);   // a read is running

// the line wanted by a line fill, fastram_addr_r is set when it starts
reg         fill_from_kick = 1'b0; // the line fill is for the kickstart
wire        kick_fill_rd = (fill_state == 2'd1) && fill_from_kick;
wire        kick_hit     = kick_line_valid && (kick_line_addr == fastram_addr_r[18:3]);

// reads on the chip bus of what gary decodes as the kickstart
wire        kick_bus_sel = (chip_addr[23:19] == 5'b11111) || (ovl && chip_addr[23:19] == 5'b00000);
reg         kick_bus_rdy_d;
wire        kick_nrdy    = !chip_as && chip_rw && kick_bus_sel && !kick_bus_rdy_d;

always @(posedge clk_sys) begin
   kick_bus_req   <= chip_rdreq && kick_bus_sel;
   kick_bus_rdy_d <= kick_bus_rdy;
end
assign kick_bus_addr = chip_addr[18:1];

always @(posedge clk_sys) begin
   kick_ack_d <= kick_ack;

   if(kick_ack != kick_ack_d) begin
      // a line has been read
      kick_line_addr  <= kick_addr_r;
      kick_line_valid <= 1'b1;
   end else if(kick_fill_rd && !kick_hit && !kick_busy) begin
      kick_req_r      <= !kick_req_r;
      kick_addr_r     <= fastram_addr_r[18:3];
   end

   // a different kickstart may be selected during reset
   if(!cpu_rst)
      kick_line_valid <= 1'b0;
end

assign kick_req  = kick_req_r;
assign kick_addr = kick_addr_r;
`endif

always @(posedge clk_sys) begin
  fastram_ready_d <= fastram_ready;
  cache_ack_d     <= cache_ack;

  cache_fill_ack  <= 1'b0;
  ram_write_ready <= 1'b0;

  if(!cpu_rst) begin
    fill_state    <= 2'd0;
    wbuf_pending  <= 1'b0;
    ram_write_ready <= 1'b0;
    wb_req        <= 1'b0;
    wb_en_d       <= 1'b0;
    wr_lock       <= 1'b0;
    fastram_sel_r <= 1'b0;
    fastram_wr_r  <= 1'b0;
  end else begin
    // sdram port transaction finished.
    if(fastram_done) begin
      fastram_sel_r <= 1'b0;
      wbuf_pending  <= 1'b0;
    end
`ifdef QSPI_KICKSTART
    if(fill_from_kick ? (kick_fill_rd && kick_hit) : (fastram_done && (fill_state == 2'd1))) begin
      fill_line  <= fill_from_kick ? kick_data : { fastram_dout, fastram_dout48 };
`else
    if(fastram_done && (fill_state == 2'd1)) begin
      fill_line  <= { fastram_dout, fastram_dout48 };
`endif
      fill_cnt   <= 2'd0;
      fill_state <= 2'd2;
    end

    case(fill_state)
      2'd0: if(cache_req && !wbuf_pending && !fastram_sel_r) begin
              // fetch the aligned 64 bit line containing the requested word
              fastram_addr_r <= { ram_addr[CACHE_ADDR_WIDTH-1:3], 2'b00 };
              fill_idx       <= ram_addr[2:1];
              fastram_wr_r   <= 1'b0;
              fastram_lds_r  <= 1'b0;
              fastram_uds_r  <= 1'b0;
`ifdef QSPI_KICKSTART
              // the kickstart is read from the flash, not the sdram
              fill_from_kick <= (ram_addr[22:19] == 4'b1111);
              fastram_sel_r  <= (ram_addr[22:19] != 4'b1111);
`else
              fastram_sel_r  <= 1'b1;
`endif
              fill_state     <= 2'd1;
            end
      2'd1: ;  // waiting for the sdram (or the flash)
      2'd2: begin
              // deliver the four words starting with the requested one
              cache_fill_ack <= 1'b1;
              case(fill_word)
                2'd0: cache_fill_dat <= fill_line[63:48];
                2'd1: cache_fill_dat <= fill_line[47:32];
                2'd2: cache_fill_dat <= fill_line[31:16];
                2'd3: cache_fill_dat <= fill_line[15: 0];
              endcase
              fill_cnt <= fill_cnt + 2'd1;
              if(fill_cnt == 2'd3) fill_state <= 2'd0;
            end
      default: fill_state <= 2'd0;
    endcase

    // write buffer: the cache raises wb_en once per write (its fsm cycles
    // through IDLE/WRITE/WB for every accepted cpu write), so the rising
    // edge marks a new write even when the tg68k keeps ram_sel asserted
    // between back to back bus cycles (e.g. the two halves of a move.l).
    // The request is latched so it survives a busy sdram port or a still
    // draining line fill.
    wb_en_d <= cache_wb_en;
    // wr_lock covers [accept .. consuming clkena]: while the (slowed) cpu
    // still presents the already acknowledged write, the cache fsm may
    // recycle through IDLE/WRITE and raise wb_en again; those stale edges
    // must not produce a second acknowledge for the same bus cycle.
    if(cpu_clkena)              wr_lock <= 1'b0;
    if(cpu_state != 2'd3)       wb_req  <= 1'b0;   // stale request dies with the write cycle
    if(cache_wb_en && !wb_en_d && !wr_lock) wb_req <= 1'b1;
    if((wb_req || (cache_wb_en && !wb_en_d)) && (cpu_state == 2'd3) && !wr_lock &&
       !wbuf_pending && !fastram_sel_r && (fill_state == 2'd0)) begin
      fastram_addr_r <= ram_addr[CACHE_ADDR_WIDTH-1:1];
      fastram_din_r  <= ram_din;
      fastram_lds_r  <= ram_lds;
      fastram_uds_r  <= ram_uds;
      fastram_wr_r   <= 1'b1;
      fastram_sel_r  <= 1'b1;
      wbuf_pending   <= 1'b1;
      wb_req         <= 1'b0;
      wr_lock        <= 1'b1;
      ram_write_ready<= 1'b1;
    end

  end
end

assign fastram_sel  = fastram_sel_r;
assign fastram_addr = {{(24-CACHE_ADDR_WIDTH){1'b0}}, fastram_addr_r};
assign fastram_lds  = fastram_lds_r;
assign fastram_uds  = fastram_uds_r;
assign fastram_din  = fastram_din_r;
assign fastram_wr   = fastram_wr_r;
assign ram_dout     = cache_dat_r;
`else
assign fastram_addr = ram_addr[23:1];
assign fastram_lds  = ram_lds;
assign fastram_uds  = ram_uds;
assign fastram_din  = ram_din;
assign fastram_wr   = (cpu_state[1:0]==2'b11) ? 1'b1 : 1'b0;
assign ram_dout     = fastram_dout;
`endif

wire [7:0] sdc_byte_out_data_fdc;   
wire [31:0] sdc_sector_fdc;  // from inside minimig/floppy
wire [3:0]  sdc_rd_fdc;      // floppy requests, see the sd card arbiter below
wire [3:0]  sdc_wr_fdc;
wire        sdc_busy_fdc;    // sd card status as seen by the floppy
wire        sdc_done_fdc;
wire        sdc_byte_in_strobe_fdc;

// ==============================================================================
// ===================================== IDE ====================================
// ==============================================================================
`ifdef ENABLE_IDE
   
// In a real minimig much of the IDE specific stuff is done on the
// microcontroller side. The concept of NanoMig (and MiSTeryNano)
// differs from this as only the necessary stuff is done on MCU
// side. Things that are hardware specific all happen in the
// FPGA. This includes the entire IDE handling.

// https://wiki.osdev.org/ATA_PIO_Mode

// state of individual drives   
reg [1:0] ide_drv_state [2];
localparam IDE_DRV_STATE_NONE    = 2'd0;  // no drive detected yet
localparam IDE_DRV_STATE_MNT     = 2'd1;  // drive mounted, but not analyzed
localparam IDE_DRV_STATE_PARSE   = 2'd2;  // parsing rdb block
localparam IDE_DRV_STATE_PRESENT = 2'd3;  // drive is usable

wire [1:0] ide_present = { ide_drv_state[1] == IDE_DRV_STATE_PRESENT,
			   ide_drv_state[0] == IDE_DRV_STATE_PRESENT };
   
// main state machine
reg ide_busy;
reg [3:0] ide_exec;
localparam IDE_EXEC_IDLE           = 4'd0;
localparam IDE_EXEC_SET_CONFIG     = 4'd1;
localparam IDE_EXEC_SET_REGS       = 4'd2;
localparam IDE_EXEC_GET_REGS       = 4'd3;
localparam IDE_EXEC_SEND_IDENTIFY  = 4'd4;
localparam IDE_EXEC_READ_SECTOR    = 4'd5;
localparam IDE_EXEC_SEND_PAYLOAD   = 4'd6;
localparam IDE_EXEC_WRITE_SECTOR   = 4'd7;
localparam IDE_EXEC_RECV_PAYLOAD   = 4'd8;

reg [8:0] ide_exec_cnt;
      
// ide commands used by kickstart 3.1 in order of usage:
// 0x10 -> initialize disk. Immediately IRQ & RDY
// 0xec -> identify drive, sends 256 words of drive description   
// 0x91 ->
reg [7:0] ide_cmd;   
     
// status bits:
// 0 - error in error register is valid
// 1 - last read
// 2 - ecc correction happened, (ab)used for IRQ signalling here
// 3 - DRQ bit
// 4 - success bit (SKC)
// 5 - write error bit (WFT), (ab)used to signal fast read here
// 6 - ready bit (RDY)
// 7 - busy bit (BSY)

reg [7:0]  ide_status;  
reg [7:0]  ide_error;   
   
reg [7:0]  ide_spb;
reg [15:0] ide_cylinder;
reg [7:0]  ide_sector;
reg [3:0]  ide_head;   
reg [8:0]  ide_sector_cnt;   // 9 bits: a count of 0 in the task file means 256
reg [7:0]  ide_io_size;   
   
reg	   ide_io_done;
reg	   ide_io_fast;
reg [7:0]  ide_features;   
reg	   ide_drv;

reg [7:0]  ide_sdc_cnt;
reg [1:0]  ide_sdc_rd;
reg [1:0]  ide_sdc_wr;
reg [31:0] ide_sdc_sector;   
   
reg [1:0] ide_reported;   
   
// The sd card is shared by the floppy and the IDE and has one owner at a
// time: only the owner's request, sector, busy, done and data strobes pass.
// The other requester sees an idle card and keeps its request pending.
localparam SD_NONE = 2'd0, SD_FDC = 2'd1, SD_IDE = 2'd2;
reg [1:0] sd_owner = SD_NONE;
wire      sd_fdc = sd_owner == SD_FDC;
wire      sd_ide = sd_owner == SD_IDE;
wire      sd_fdc_req = |{ sdc_rd_fdc, sdc_wr_fdc };
wire      sd_ide_req = |{ ide_sdc_rd, ide_sdc_wr };

always @(posedge clk_sys) begin
   if(sd_owner == SD_NONE) begin
      if(!sdc_busy) begin
         if(sd_fdc_req)      sd_owner <= SD_FDC;
         else if(sd_ide_req) sd_owner <= SD_IDE;
      end
   end else
      // A requester holds its request until the card is busy for it and
      // starts a new one only after the card is idle again. The owner is
      // released when the card is idle and the owner has no request: after
      // its request has been served, or when it withdrew a request the card
      // had not taken yet (an Amiga reset clears the floppy's request).
      if(!sdc_busy && !(sd_fdc ? sd_fdc_req : sd_ide_req))
         sd_owner <= SD_NONE;
end

assign sdc_sector  = sd_ide ? ide_sdc_sector : sdc_sector_fdc;
assign sdc_rd      = { 2'b00, sd_ide ? ide_sdc_rd : 2'b00, sd_fdc ? sdc_rd_fdc : 4'b0000 };
assign sdc_wr      = { 2'b00, sd_ide ? ide_sdc_wr : 2'b00, sd_fdc ? sdc_wr_fdc : 4'b0000 };
assign sdc_busy_fdc           = sd_fdc && sdc_busy;
assign sdc_done_fdc           = sd_fdc && sdc_done;
assign sdc_byte_in_strobe_fdc = sd_fdc && sdc_byte_in_strobe;
wire   sdc_busy_ide           = sd_ide && sdc_busy;
wire   sdc_done_ide           = sd_ide && sdc_done;
wire   sdc_byte_in_strobe_ide = sd_ide && sdc_byte_in_strobe;

localparam DRIVES = 2;
   
// default drive parameters. Should be taken from RDB sector 0   
reg [15:0] cylinders[DRIVES];
reg [7:0] sectors[DRIVES];
reg [4:0] heads[DRIVES];

// next block of the image to be searched for the RDB (0..15). Counts
// up with every request and wraps to 0 after block 15.
reg [3:0] rdb_blk[DRIVES];

// expected 'RDSK' header character at sdc_byte_addr 0..3
wire [7:0] rdsk_chr = sdc_byte_addr[1]?(sdc_byte_addr[0]?"K":"S"):(sdc_byte_addr[0]?"D":"R");

// total sectors could be calculated from cylinders * sectors * heads
// which requires DSP units. Instead we simply use the image size
// divided by 512
reg [31:0] total_sectors[DRIVES];

// TODO:
// - make sure we know which drive we are currently initializing
// - use seperate state for both disks
always @(posedge clk_sys) begin
   integer drv;

   for(drv = 0; drv < DRIVES; drv = drv+1) begin
      if (sdc_img_mounted[4+drv]) begin
         if( !sdc_img_size ) begin
            // image has been removed
            if(sdc_img_mounted[4+drv]) ide_drv_state[drv] <= IDE_DRV_STATE_NONE;
         end else begin
            // image has just been mounted. Examine it further
            // by reading first sector.
            if(sdc_img_mounted[4+drv] && (ide_drv_state[drv] == IDE_DRV_STATE_NONE)) begin
               $display("HDD%0d: Total sector size: %0d", drv, sdc_img_size[40:9]);
               total_sectors[drv] <= sdc_img_size[40:9];
               ide_drv_state[drv] <= IDE_DRV_STATE_MNT;
            end
         end
      end

      // check if drive is in state IDE_DRV_STATE_MNT and no sd read is in progress.
      // Request block rdb_blk, one drive at a time as sector and rd are shared.
      if(!ide_sdc_rd && !sdc_busy_ide) begin
         if(ide_drv_state[drv] == IDE_DRV_STATE_MNT &&
            (drv == 0 || ide_drv_state[0] != IDE_DRV_STATE_MNT)) begin
            ide_sdc_sector <= { 28'd0, rdb_blk[drv] };
            ide_sdc_rd[drv] <= 1'b1;
         end
      end

      // restart the rdb search for the next image
      if(ide_drv_state[drv] == IDE_DRV_STATE_NONE) rdb_blk[drv] <= 4'd0;

      // check if amiga wants to read a sector
      if(!sdc_busy_ide && !ide_sdc_rd && ide_exec == IDE_EXEC_READ_SECTOR ) begin
         // this really only works with HW multipliers in the FPGA
         ide_sdc_sector <= (ide_cylinder * heads[ide_drv] + ide_head) * sectors[ide_drv] +
                     ide_sector - 1;

         // TODO: check why this message comes twice, the test for !ide_sdc_rd
         // should prevent that
         $display("IDE%0d RD %0d/%0d/%0d -> %0d", ide_drv,
                  ide_cylinder, ide_head, ide_sector,
                  (ide_cylinder * heads[ide_drv] + ide_head) * sectors[ide_drv] +
                  ide_sector - 1);

         ide_sdc_rd[ide_drv] <= 1'b1;
      end

      // check if amiga wants to write
      if (!sdc_busy_ide && !ide_sdc_wr && ide_exec == IDE_EXEC_WRITE_SECTOR ) begin
         // this really only works with HW multipliers in the FPGA
         ide_sdc_sector <= (ide_cylinder * heads[ide_drv] + ide_head) * sectors[ide_drv] +
                     ide_sector - 1;

         $display("IDE%0d WR %0d/%0d/%0d -> %0d", ide_drv,
                  ide_cylinder, ide_head, ide_sector,
                  (ide_cylinder * heads[ide_drv] + ide_head) * sectors[ide_drv] +
                  ide_sector - 1);

         ide_sdc_wr[ide_drv] <= 1'b1;
      end

      // sd card has accepted read request
      if ( ide_sdc_rd && sdc_busy_ide ) begin
         ide_sdc_rd <= 2'b00;

         // parse rdb unless the amiga has requested this sector
         if( ide_exec != IDE_EXEC_READ_SECTOR )
            if( ide_sdc_rd[drv]) begin
               ide_drv_state[drv] <= IDE_DRV_STATE_PARSE;
               rdb_blk[drv] <= rdb_blk[drv] + 4'd1;
            end
      end

      // sd card has accepted write request
      if ( ide_sdc_wr && sdc_busy_ide ) begin
         ide_sdc_wr <= 2'b00;

      // ...
      end

      // parsing the rdb in one of the first 16 blocks of the harddisk image
      // gives the cylinders, heads and sectors to be used
      if ( (ide_drv_state[drv] == IDE_DRV_STATE_PARSE) && sdc_byte_in_strobe_ide ) begin
         // no 'RDSK' header in this block: try the next block or give up
         // if rdb_blk has wrapped to 0, i.e. block 15 was the last one
         if ( sdc_byte_addr[8:2] == 7'd0 && sdc_byte_in_data != rdsk_chr )
            ide_drv_state[drv] <= (rdb_blk[drv] == 4'd0)?IDE_DRV_STATE_NONE:IDE_DRV_STATE_MNT;

         case ( sdc_byte_addr )
            // long word 16 contains cylinders
            16*4+2: cylinders[drv][15:8] <= sdc_byte_in_data;
            16*4+3: cylinders[drv][ 7:0] <= sdc_byte_in_data;
            // long word 17 contains sectors
            17*4+3: sectors[drv] <= sdc_byte_in_data;
            // long word 18 contains heads
            18*4+3: heads[drv] <= sdc_byte_in_data[4:0];

            // TODO: emit "drive changed" signal and make sure ide config
            // is being updated
            511: begin
               ide_drv_state[drv] <= IDE_DRV_STATE_PRESENT;
               $display("IDE%0d CHS %0d/%0d/%0d", drv, cylinders[drv], heads[drv], sectors[drv]);
            end
         endcase
      end
   end

   // this is a minimal reset to ensure no drive is mounted
   // on power-up while keeping logic usage low; adding reset logic
   // to entire block considerably increases logic usage
   if (por) begin
      for(drv = 0; drv < DRIVES; drv = drv+1) begin
          ide_drv_state[drv] <= IDE_DRV_STATE_NONE;
      end
   end
end

// ide requests:
// 110 - reset
// 000 - write to mgmt address 5
// 100 - new command
// 101 - data send/recv
wire [5:0] ide_request;
wire       ide_reset_ack = !reset && (ide_request[2:0] == 3'b110) &&
                           (ide_exec == IDE_EXEC_IDLE) && !ide_busy;

// IDE management signals   
wire [15:0] ide_writedata;   
wire [15:0] ide_readdata;   

always @(posedge clk_sys, posedge reset) begin
   if(reset) begin
      ide_busy <= 1'b0;      
      ide_exec <= IDE_EXEC_IDLE;
      ide_cmd <= 8'h00;      

      // set default register contents
      ide_io_done <= 1'b0;
      ide_io_fast <= 1'b0;
      ide_features <= 8'h00;

      ide_reported   <= 2'b00;      
      ide_spb        <= 8'd16;      
      ide_error      <= 8'h00;      
      ide_status     <= 8'h00;      
      ide_drv        <= 1'b0;      
      ide_cylinder   <= 16'd0;
      ide_sector     <= 8'd1;
      ide_sector_cnt <= 8'd0;
      ide_io_size    <= 8'd1;
   end else begin // if (reset)
      
      if(!ide_busy && !ide_reset_ack) begin
	   // check if the presence of drives has changed ...
	   if(ide_reported != ide_present) begin

	      // ... and send updated config byte if so
	      ide_exec <= IDE_EXEC_SET_CONFIG;
	      ide_exec_cnt <= 9'd0;

	      // at least one drive?
	      if(ide_present) ide_status <= 8'b0100_0000;  // drive ready
	      else	      ide_status <= 8'b0000_0000;  // no drive ready ...
	      
	      ide_reported <= ide_present;	      
	   end
	   
	   // check if a command request has been received for ide0
	   // ide1 is currently not supported (and so is ide0 slave)
	   if(ide_request[2:0] == 3'b100) begin
	      // new command received
	      ide_status <= 8'h00;    // clear status
	      ide_error <= 8'h00;     // clear error

	      // read registers once a command has been received
	      ide_busy <= 1'b1;	      
	      ide_exec <= IDE_EXEC_GET_REGS;
	      ide_exec_cnt <= 9'd0;	      
	   end

	   // request to continue a multi sector transfer that
	   // exceeds the max io size
	   if(ide_request[2:0] == 3'b101) begin
	      // check if it's a read or write in progress

	      if ( ide_cmd == 8'hc4 || ide_cmd[7:4] == 4'h2 ) begin
		 // read multiple or read sectors: jump right to next read
		 ide_exec <= IDE_EXEC_READ_SECTOR;
		 ide_exec_cnt <= 9'd0;

		 ide_busy <= 1'b1;	      

		 // check how many sectors can be sent in this
		 // transfer
		 if ( ide_sector_cnt < ide_spb ) begin
		    ide_sdc_cnt <= ide_sector_cnt;
		    ide_io_size <= ide_sector_cnt;
		 end else begin
                    ide_sdc_cnt <= ide_spb;
		    ide_io_size <= ide_spb;
		 end
	      end else begin // if ( ide_cmd == 8'hc4 )
		 // write (single and multiple), read data written by amiga
		 ide_exec <= IDE_EXEC_WRITE_SECTOR;
		 ide_busy <= 1'b1;	      
	      end
	      
	   end
      end // if (!ide_busy)
      
      case (ide_exec)

	IDE_EXEC_SET_CONFIG: begin
	   // this state is only ever reached if a disk image
	   // has been detected
	   
	   // send just 1 register word
	   if ( ide_exec_cnt != { 8'd0, 1'b1 } )
	     ide_exec_cnt <= ide_exec_cnt + 9'd1;
	   else begin
	      // done sending config word, now send registers if disk present
	      ide_exec <= IDE_EXEC_SET_REGS;
	      ide_exec_cnt <= 9'd0;	      
	   end
	end

	IDE_EXEC_SEND_PAYLOAD: begin
	   // transmit 256 words of payload
	   if ( sdc_byte_in_strobe_ide && sdc_byte_addr == 9'd511 ) begin
	      // decrease sector counter and increase sector number.
	      ide_sector_cnt <= ide_sector_cnt - 8'd1;

	      // advance to next sector
	      // ide_sector goes from 1 to sectors,
	      // ide_head goes from 0 to heads-1
	      if ( ide_sector < sectors[ide_drv] )
		ide_sector <= ide_sector + 8'd1;
	      else begin
		 ide_sector <= 8'd1;
		 if( ide_head < heads[ide_drv]-1 )
		   ide_head <= ide_head + 8'd1;
		 else begin
		    ide_head <= 8'd0;
		    ide_cylinder <= ide_cylinder + 16'd1;
		 end
	      end
	      
	      ide_sdc_cnt <= ide_sdc_cnt - 8'd1;	      

	      if ( ide_sdc_cnt <= 1 ) begin
		 // finally send the registers incl irq		 
		 ide_status[3:2] <= 2'b11;  // raise irq and drq

		 // all requested sectors sent?
		 if( ide_sector_cnt <= 1 )
		   ide_status[1] <= 1'b1; // set 'last read' flag

		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;
	      end else begin
		 // jump right to next read
		 ide_exec <= IDE_EXEC_READ_SECTOR;
		 ide_exec_cnt <= 9'd0;
	      end
	   end
	end
	
	IDE_EXEC_SEND_IDENTIFY: begin
	   // transmit 256 words of drive identification data
	   if ( ide_exec_cnt != { 8'd255, 1'b1 } )
	     ide_exec_cnt <= ide_exec_cnt + 9'd1;
	   else begin
	      // finally send the registers incl irq
	      ide_status[3:0] <= 4'b1110;  // raise irq, drq, last read
	      ide_exec <= IDE_EXEC_SET_REGS;
	      ide_exec_cnt <= 9'd0;	      	      
	   end
	end
	
	IDE_EXEC_READ_SECTOR: begin
	   // sd card has accepted request
	   if ( ide_sdc_rd && sdc_busy_ide ) begin
	      ide_exec <= IDE_EXEC_SEND_PAYLOAD;
	   end
	end

	IDE_EXEC_WRITE_SECTOR: begin
	   // sd card has accepted request
	   if ( ide_sdc_wr && sdc_busy_ide ) begin
	      ide_exec <= IDE_EXEC_RECV_PAYLOAD;
	      ide_exec_cnt <= 9'd0;
	   end
	end

	IDE_EXEC_RECV_PAYLOAD: begin
	   // acknowwledge by IRQ once sd card has received the full sector
	   if ( sdc_done_ide ) begin

	      // decrease sector counter and increase sector number.
	      ide_sector_cnt <= ide_sector_cnt - 8'd1;

	      // advance to next sector
	      // ide_sector goes from 1 to sectors,
	      // ide_head goes from 0 to heads-1
		   if ( ide_sector < sectors[ide_drv] )
		ide_sector <= ide_sector + 8'd1;
	      else begin
		 ide_sector <= 8'd1;
			  if( ide_head < heads[ide_drv]-1 )
		   ide_head <= ide_head + 8'd1;
		 else begin
		    ide_head <= 8'd0;
		    ide_cylinder <= ide_cylinder + 16'd1;
		 end
	      end
	      
	      ide_sdc_cnt <= ide_sdc_cnt - 8'd1;	      

	      // check if sdc sector counter is/will be down to zero
	      if ( ide_sdc_cnt <= 1 ) begin
		 // all sectors have been written

		 // check how many sectors can be sent in next
		 // transfer
		 if ( ide_sector_cnt > 1 ) begin
		    ide_status[3] <= 1'b1;  // more data to send: keep drq active

		    // TODO: Test this by sending more than 32 sectors at once
		    
		    // ide_sector_cnt has just been decreased in this same event
		    // so the following needs to assume it's not been decreased, yet
		    if ( (ide_sector_cnt-1) < ide_spb ) begin
		       ide_sdc_cnt <= ide_sector_cnt - 1;
		       ide_io_size <= ide_sector_cnt - 1;
		    end else begin
                       ide_sdc_cnt <= ide_spb;
		       ide_io_size <= ide_spb;
		    end
		 end else
		   ide_status[3] <= 1'b0;  // no more data to send: no drq

		 // keep drq raised if not all sectors have been written
		 ide_status[3] <= (ide_sector_cnt > 1);
		 ide_status[2] <= 1'b1;  // raise irq
		 ide_status[6] <= 1'b1;  // raise rdy
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;
	      end else begin
		 // more sectors to write
		 ide_exec <= IDE_EXEC_WRITE_SECTOR;
		 ide_busy <= 1'b1;	      
	      end
	   end	 
	end
      

	IDE_EXEC_GET_REGS: begin
	   // process incoming data
	   if ( ide_exec_cnt[0] ) begin
	      case (ide_exec_cnt[5:1])
		0: begin
		   ide_features <= ide_readdata[15:8];
		   ide_io_fast  <= ide_readdata[1];
		   ide_io_done  <= ide_readdata[0];
		end
		1: begin
		   ide_sector     <= ide_readdata[15:8];
		   // ATA: a sector count of 0 means 256 sectors
		   ide_sector_cnt <= { ide_readdata[7:0] == 8'd0, ide_readdata[7:0] };
		end
		2: ide_cylinder <= ide_readdata;
		// unused 3: { ide_sector[15:8], ide_sector_cnt[15:8] } <= ide_readdata;
		// unused 4: ide_cylinder[31:16] <= ide_readdata;
		5: begin
		   // bit 7 and 5 should always be 1, bit 4 identifies master or slave drive
		   ide_cmd  <= ide_readdata[15:8];
		   ide_drv  <= ide_readdata[4];
		   ide_head <= ide_readdata[3:0];
		end
	      endcase
	   end // if ( ide_exec_cnt[0] )
	   
	   // receive 6 register words
	   if ( ide_exec_cnt != { 8'd5, 1'b1 } )
	     ide_exec_cnt <= ide_exec_cnt + 9'd1;

	   // check if the requested drive is actually present
	   // TODO: try ide_present[ide_readdata[4]]
	   else if((!ide_readdata[4] && ide_present[0]) ||
		   ( ide_readdata[4] && ide_present[1]) /* -> ide_drv */) begin
	      ide_status <= 8'b0100_0000;  // drive ready

	      // done receiving registers, determine how to
	      // continue. Now the ide_cmd is valid and can
	      // be examined
	      if ( ide_readdata[15:12] /* -> ide_cmd[7:4] */ == 4'h1 ) begin
		 // command 1x: initialize
		 // this command is just acknowledged without
		 // any further action
		 ide_status[2] <= 1'b1;  // raise irq
		 
		 // write registers incl the status
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;	      
		 
	      end else if ( ide_readdata[15:8] /* -> ide_cmd */ == 8'hec ) begin
		 // command ec: identify drive
		 // sends 256 words of drive description
		 ide_exec <= IDE_EXEC_SEND_IDENTIFY;
		 ide_exec_cnt <= 9'd0;	      
		 
	      end else if ( ide_readdata[15:12] /* -> ide_cmd[7:4] */ == 4'h2 ) begin
		 // command 2x: read
		 // sends 256 words of actual payload

		 // request sector from sd card
		 ide_sdc_cnt <= 8'd1;				  
		 ide_io_size <= 8'd1;
		 
		 ide_exec <= IDE_EXEC_READ_SECTOR;		 		 
		 ide_exec_cnt <= 9'd0;	      
		 
	      end else if ( ide_readdata[15:8] /* -> ide_cmd */ == 8'hc4 ) begin
		 // command c4: read multiple
		 // sends cnt * 256 words of actual payload

		 // request sectors from sd card		 
		 // check how many sectors can be sent in this transfer
		 if ( ide_sector_cnt < ide_spb ) begin
		    ide_sdc_cnt <= ide_sector_cnt;
		    ide_io_size <= ide_sector_cnt;
		 end else begin
                    ide_sdc_cnt <= ide_spb;
		    ide_io_size <= ide_spb;
		 end
		 
		 ide_exec <= IDE_EXEC_READ_SECTOR;		 		 
		 ide_exec_cnt <= 9'd0;	      
		 
	      end else if (ide_readdata[15:8] /* ->  ide_cmd */ == 8'h91 ) begin
		 // command 91: set drive parameters
		 ide_status[2] <= 1'b1;  // raise irq
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;	      

	      end else if ( ide_readdata[15:8] /* -> ide_cmd */ == 8'hc6) begin
		 // command c6: set multiple
		 ide_spb <= ide_sector_cnt;
		 		 
		 ide_status[2] <= 1'b1;  // raise irq
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;	      
		 
	      end else if ( ide_readdata[15:12] /* -> ide_cmd[7:4] */ == 4'h3) begin
		 // command 3x: write

		 ide_status[3:2] <= 2'b11;  // raise irq and drq
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;	      
		 		 
		 // prepare to write one sector to sd card
		 ide_sdc_cnt <= 8'd1;				  
		 ide_io_size <= 8'd1;
		 
	      end else if ( ide_readdata[15:8] /* -> ide_cmd */ == 8'hc5) begin
		 // command c5: write multiple

		 ide_status[3:2] <= 2'b11;  // raise irq and drq
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;	      
		 		 
		 // check how many sectors can be sent in this transfer
		 if ( ide_sector_cnt < ide_spb ) begin
		    ide_sdc_cnt <= ide_sector_cnt;
		    ide_io_size <= ide_sector_cnt;
		 end else begin
                    ide_sdc_cnt <= ide_spb;
		    ide_io_size <= ide_spb;
		 end

	      end else begin

		 // unknown command TODO
		 ide_status[0] <= 1'b1;  // raise error
		 ide_status[2] <= 1'b1;  // raise irq
		 ide_error <= 8'h04;     // abort
		 
		 ide_exec <= IDE_EXEC_SET_REGS;
		 ide_exec_cnt <= 9'd0;	      
	      end
	   end else begin
	      // drive not enabled
	      ide_status[0] <= 1'b1;  // raise error
	      ide_status[2] <= 1'b1;  // raise irq
	      ide_error <= 8'h04;     // abort
	      
	      ide_exec <= IDE_EXEC_SET_REGS;
	      ide_exec_cnt <= 9'd0;	      
	   end
	end
	
	IDE_EXEC_SET_REGS: begin
	   // send 6 register words
	   if ( ide_exec_cnt != { 8'd5, 1'b1 } )
	     ide_exec_cnt <= ide_exec_cnt + 9'd1;
	   else begin
	      // done sending registers
	      ide_busy <= 1'b0;
	      ide_exec <= IDE_EXEC_IDLE;
	      ide_exec_cnt <= 9'd0;
	   end
	end
	
      endcase
      
   end
end   

// IDE identify device reply
wire [15:0] ide_identify_data =
	    (ide_exec_cnt[8:1] ==  8'd0)?16'h0040:  //word 0 -> bit 6 = fixed drive
	    (ide_exec_cnt[8:1] ==  8'd1)?cylinders[ide_drv]: //word 1
	    //word 2 reserved
	    (ide_exec_cnt[8:1] ==  8'd3)?heads[ide_drv]:  //word 3
	    //word 4 obsolete
	    //word 5 obsolete
	    (ide_exec_cnt[8:1] ==  8'd6)?sectors[ide_drv]:   //word 6
	    //word 7 vendor specific
	    //word 8 vendor specific
	    //word 9 vendor specific
	    (ide_exec_cnt[8:1] == 8'd10)?"AO":	//word 10
	    (ide_exec_cnt[8:1] == 8'd11)?"HD":	//word 11
	    (ide_exec_cnt[8:1] == 8'd12)?"00":	//word 12
	    (ide_exec_cnt[8:1] == 8'd13)?"00":	//word 13
	    (ide_exec_cnt[8:1] == 8'd14)?"0 ":	//word 14
	    (ide_exec_cnt[8:1] == 8'd15)?"  ":	//word 15
	    (ide_exec_cnt[8:1] == 8'd16)?"  ":	//word 16
	    (ide_exec_cnt[8:1] == 8'd17)?"  ":	//word 17
	    (ide_exec_cnt[8:1] == 8'd18)?"  ":	//word 18
	    (ide_exec_cnt[8:1] == 8'd19)?"  ":	//word 19
	    (ide_exec_cnt[8:1] == 8'd20)?16'd3:	//word 20 buffer type
	    (ide_exec_cnt[8:1] == 8'd21)?16'd512:	//word 21 cache size
	    (ide_exec_cnt[8:1] == 8'd22)?16'd4:	//word 22 number of ecc bytes
	    //words 23..26 firmware revision
	    ((ide_exec_cnt[8:1] >= 8'd27)&&(ide_exec_cnt[8:1] <= 8'd46))?"  ": //words 27..46 model number
	    (ide_exec_cnt[8:1] == 8'd47)?16'h8020:	//word 47 max multiple sectors
	    (ide_exec_cnt[8:1] == 8'd48)?16'd1:	//word 48 dword io
	    (ide_exec_cnt[8:1] == 8'd49)?16'b0000_0000_0000_0000: // 9 - word 49 lba not supported
	    (ide_exec_cnt[8:1] == 8'd50)?16'h4001:	//word 50 reserved
	    (ide_exec_cnt[8:1] == 8'd51)?16'h0200:	//word 51 pio timing
	    (ide_exec_cnt[8:1] == 8'd52)?16'h0200:	//word 52 pio timing
	    (ide_exec_cnt[8:1] == 8'd53)?16'h0007:	//word 53 valid fields
	    (ide_exec_cnt[8:1] == 8'd54)?cylinders[ide_drv]:     //word 54
	    (ide_exec_cnt[8:1] == 8'd55)?heads[ide_drv]:	        //word 55
	    (ide_exec_cnt[8:1] == 8'd56)?sectors[ide_drv]:       //word 56
	    (ide_exec_cnt[8:1] == 8'd57)?total_sectors[ide_drv][15:0]://word 57
	    (ide_exec_cnt[8:1] == 8'd58)?total_sectors[ide_drv][31:16]://word 58
	    (ide_exec_cnt[8:1] == 8'd59)?16'h110:	//word 59 multiple sectors
	    //word 60 LBA-28
	    //word 61 LBA-28
	    //word 62 single word dma modes
	    //word 63 multiple word dma modes
	    //word 64 pio modes
	    (ide_exec_cnt[8:1] == 8'd65)?16'd120:       //word 65..68
	    (ide_exec_cnt[8:1] == 8'd66)?16'd120:
	    (ide_exec_cnt[8:1] == 8'd67)?16'd120:
	    (ide_exec_cnt[8:1] == 8'd68)?16'd120:
	    //word 69..79
	    (ide_exec_cnt[8:1] == 8'd80)?16'h007E:	//word 80 ata modes
	    //word 81 minor version number
	    (ide_exec_cnt[8:1] == 8'd82)?16'b0100_0010_0000_0000: // 14, 9 - word 82 supported commands
	    (ide_exec_cnt[8:1] == 8'd83)?16'b0111_0000_0000_0000: // 14, 13, 12 - word 83
	    (ide_exec_cnt[8:1] == 8'd84)?16'b0100_0000_0000_0000: // 14 - word 84
	    (ide_exec_cnt[8:1] == 8'd85)?16'b0100_0010_0000_0000: // 14, 9 - word 85
	    (ide_exec_cnt[8:1] == 8'd86)?16'b0111_0000_0000_0000: // 14, 13, 12 - word 86
	    (ide_exec_cnt[8:1] == 8'd87)?16'b0100_0000_0000_0000: // 14 - word 87
	    //word 88
	    //word 89..92
	    (ide_exec_cnt[8:1] == 8'd93)?16'b0110_0011_0000_1011: // 14, 13, 9, 8, 3, 1, 0 - word 93
	    //word 94..99
	    //word 100 LBA-48
	    //word 101 LBA-48
	    //word 102 LBA-48
	    //word 103 LBA-48
	    16'h0000;
      
// A write to management register 5 clears the reset request and sets status.
wire [4:0] ide_address = ide_reset_ack ? 5'd5 :
                         { 1'b0,                                // only support ide0
	   (ide_exec == IDE_EXEC_SET_CONFIG)?4'd6:              // config is management register 6
	   (ide_exec == IDE_EXEC_SET_REGS)?ide_exec_cnt[4:1]:   // write registers via mgmt registers 0 .. 5
	   (ide_exec == IDE_EXEC_GET_REGS)?ide_exec_cnt[4:1]:   // read -"-
	   (ide_exec == IDE_EXEC_SEND_IDENTIFY)?4'd15:          // data transfer from/to ide0 via register 15
	   (ide_exec == IDE_EXEC_READ_SECTOR)?4'd15:            // -"-
	   (ide_exec == IDE_EXEC_SEND_PAYLOAD)?4'd15:           // -"-
	   (ide_exec == IDE_EXEC_WRITE_SECTOR)?4'd15:           // -"-
	   (ide_exec == IDE_EXEC_RECV_PAYLOAD)?4'd15:           // -"-
	   4'd0 };   

// data for "set register"
wire [15:0] ide_set_register_data =
     (ide_exec_cnt[4:1] == 4'd0)?{ide_error, ide_io_size}:             // error, io size
     (ide_exec_cnt[4:1] == 4'd1)?{ide_sector, ide_sector_cnt[7:0]}:    // sector, sector_count
     (ide_exec_cnt[4:1] == 4'd2)?ide_cylinder:                         // cylinder
     (ide_exec_cnt[4:1] == 4'd3)?16'h0000:                             // sector hi, sector_count hi
     (ide_exec_cnt[4:1] == 4'd4)?16'h0000:                             // cylinder high
     (ide_exec_cnt[4:1] == 4'd5)?{ide_status,3'b101,ide_drv,ide_head}: // status, drv_addr
     16'h00_00;

// assemble words from bytes
reg [7:0] sdc_even_byte;   
always @(posedge clk_sys)
  if ( sdc_byte_in_strobe_ide && !sdc_byte_addr[0] )
    sdc_even_byte <= sdc_byte_in_data;

// wire [15:0] ide_payload_data = ide_drv?{ sdc_byte_in_data, sdc_even_byte }:16'h0000;  
wire [15:0] ide_payload_data = { sdc_byte_in_data, sdc_even_byte };  

// configure the presence of the drives
wire [15:0] ide_config_data = { 8'h00, 
				(ide_drv_state[1] == IDE_DRV_STATE_PRESENT)?4'hf:4'h0, 
				(ide_drv_state[0] == IDE_DRV_STATE_PRESENT)?4'hf:4'h0 };   
	    
// multiplex data to be written to the ide management interface   
assign ide_writedata =
      ide_reset_ack ? ((|ide_present) ? 16'h40A0 : 16'h00A0) :
      (ide_exec == IDE_EXEC_SEND_IDENTIFY)?ide_identify_data:
      (ide_exec == IDE_EXEC_READ_SECTOR)?ide_payload_data:
      (ide_exec == IDE_EXEC_SEND_PAYLOAD)?ide_payload_data:
      (ide_exec == IDE_EXEC_SET_REGS)?ide_set_register_data:
      (ide_exec == IDE_EXEC_SET_CONFIG)?ide_config_data:
      16'h0000;

// there some side effects of this besides writing the data itself
// writing to address 5
   // clears the request
   // clears io_wait
   // bit[13]: fast read
   // bit[10]: irq
   // bit[9]:  last_read

// generate read and write signals for the ide management interface   
wire ide_read = !ide_exec_cnt[0] &&
     (ide_exec == IDE_EXEC_GET_REGS); 

// write data comes from the IDE while it owns the sd card
wire ide_active = sd_ide;

// IDE payload is being received in 16 bit words from but is being sent
// as bytes to the SD card
reg [7:0] ide_readdataD;
assign sdc_byte_out_data = ide_active?
			   // get all odd bytes from latch except the first one which wasn't latched
			   (!sdc_byte_addr[0]?ide_readdata[7:0]:((sdc_byte_addr==1)?ide_readdata[15:8]:ide_readdataD)):
			   sdc_byte_out_data_fdc;   
   
// The sd card just requests addresses and minimig returns matching data. The ide uses ide_write
// as a trigger signal to advance to the next (word) address. We thus generate a trigger
// whenever the address sent by SD card changes. This can then be used as a write
// signal to minimigs ide interface.
reg sdc_addr_toggle;   
always @(posedge clk_sys) begin
   reg last_sdc_addr;   
   reg latch_data;   
   last_sdc_addr <= sdc_byte_addr[0];

   // generate a ide data trigger whenever an even address was reached
   sdc_addr_toggle <= !last_sdc_addr &&  sdc_byte_addr[0];
   // generate a latch signal for the resulting ide read data when
   // an odd address is being reached
   latch_data      <=  last_sdc_addr && !sdc_byte_addr[0];      
   if(latch_data) ide_readdataD <= ide_readdata[15:8];
//   if(last_sdc_addr && !sdc_byte_addr[0])
//     ide_readdataD <= ide_readdata;
end

wire ide_write = ide_reset_ack || (!ide_exec_cnt[0] && (
     (ide_exec == IDE_EXEC_SET_CONFIG) || 
     (ide_exec == IDE_EXEC_SET_REGS) || 
     (ide_exec == IDE_EXEC_SEND_IDENTIFY))

     // the sd card takes the next word of a sector it writes each time its
     // byte address becomes odd. That address also runs for the MCU's own
     // card accesses (e.g. FTP, image handling): words are only taken while
     // the card is busy for the IDE, or they would be lost for the sector.
     ||((ide_exec == IDE_EXEC_WRITE_SECTOR) && sdc_addr_toggle && sdc_busy_ide)
     ||((ide_exec == IDE_EXEC_RECV_PAYLOAD) && sdc_addr_toggle && sdc_busy_ide)

     // forward the word every second byte received from the sd card
     ||((ide_exec == IDE_EXEC_SEND_PAYLOAD) && sdc_byte_in_strobe_ide && sdc_byte_addr[0]));

`else // !`ifdef ENABLE_IDE
assign sdc_sector = sdc_sector_fdc;
assign sdc_rd = { 4'b0000, sdc_rd_fdc };
assign sdc_wr = { 4'b0000, sdc_wr_fdc };
assign sdc_busy_fdc           = sdc_busy;
assign sdc_done_fdc           = sdc_done;
assign sdc_byte_in_strobe_fdc = sdc_byte_in_strobe;
assign sdc_byte_out_data = sdc_byte_out_data_fdc;
`endif // !`ifdef ENABLE_IDE
   
///////////////////////////////////////////////////////////////////////

// apply blanking to video. May actually not be needed as the HDMI
// encoder does its own blanking. But it's nice for simulation
wire [7:0] red, green, blue;   
wire	   hbl, vbl;
wire [8:0] htotal;   
wire [3:0] r_in = (hbl||vbl)?4'h0:red[7:4];
wire [3:0] g_in = (hbl||vbl)?4'h0:green[7:4];
wire [3:0] b_in = (hbl||vbl)?4'h0:blue[7:4];   

wire [1:0] res;   
wire	   hs_in, vs_in;   

// JOY0 is actually the joystick port and and joy1 is being driven by usb mouse data
// JOY2 and JOY3 
wire [15:0] JOY0 = { 8'h00, joystick0 };   
wire [15:0] JOY1 = { 8'h00, joystick1 };   
wire [15:0] JOY2 = 16'h0000;
wire [15:0] JOY3 = 16'h0000;   
wire [15:0] JOYA0 = 16'h0000;
wire [15:0] JOYA1 = 16'h0000;

// minimig reads the kickstart at sram addresses $780000-$7FFFFF. Without a
// copy in the sdram the word comes from the flash.
`ifdef QSPI_KICKSTART_68K
assign kick_sel  = (chip_addr[23:19] == 5'b11111) || (ovl && chip_addr[23:19] == 5'b00000);
assign kick_addr = chip_addr[18:1];
assign kick_as_n = chip_as;
assign kick_rw   = chip_rw;
wire [15:0] ramdata_in_kick = (ram_address[22:19] == 4'b1111) ? kick_data : ramdata_in;
wire        kick_nrdy = 1'b0;       // it's always there in time
`elsif QSPI_KICKSTART
wire [15:0] ramdata_in_kick = (ram_address[22:19] == 4'b1111) ? kick_bus_data : ramdata_in;
`else
wire [15:0] ramdata_in_kick = ramdata_in;
`endif

/* ======================================================================================== */
/* =============================== internal ROM and RAM =================================== */
/* ======================================================================================== */

/* option to map a (small) internal rom. This can be useful for testing if
   flash and/or sdram aren't working properly during board bringup */
`ifdef ENABLE_INT_ROM

reg [15:0] rom[1024];  // 2kbytes rom

// here, one of the rom images from the test_roms directory may be selected
`ifdef ENABLE_INT_ROM_BLINK_LED
initial $readmemh("test_roms/pwr_led_blink.hex", rom);   // pwr_led_blink is a very basic cpu test
`elsif ENABLE_INT_ROM_VIDEO_INIT
initial $readmemh("test_roms/video_init.hex", rom);
`elsif ENABLE_INT_ROM_FLASH_READ
initial $readmemh("test_roms/flash_read.hex", rom);
`elsif ENABLE_INT_ROM_RAM_TEST
initial $readmemh("test_roms/ram_test.hex", rom);
`else
$error "Please specify a ROM to use internally"
`endif

reg [15:0] romD;
always_ff @(posedge clk_sys)
  if(clk7n_en && !_ram_oe)
    romD <= rom[ram_address[10:1]];

wire int_rom_sel = ram_address[22:11] == 12'hf00;

`ifdef ENABLE_INT_RAM

/* additionally to the internal rom, some internal ram can also be enabled */
/* This is needed even for very basic tests as e.g. a working amiga video needs a */
/* copper list in ram */

reg [7:0] raml[1024];  // 2kbytes ram
reg [7:0] ramh[1024];

wire int_ram_sel = ram_address[23:11] == 13'h0000;
reg [15:0] ramD;
always_ff @(posedge clk_sys) begin
   if(clk7n_en) begin
      if(!_ram_oe)
	ramD <= { ramh[ram_address[10:1]], raml[ram_address[10:1]] };
   end
   
   if(!_ram_we && int_ram_sel) begin
      if(!_ram_bhe) ramh[ram_address[10:1]] <= ram_data[15:8];
      if(!_ram_ble) raml[ram_address[10:1]] <= ram_data[7:0];
   end
end

wire [15:0] ramdata_in_ext = int_rom_sel?romD:int_ram_sel?ramD:ramdata_in_kick;
`else // !`ifdef ENABLE_INT_RAM

// only rom enabled
wire [15:0] ramdata_in_ext = int_rom_sel?romD:ramdata_in_kick;
`endif

`else
wire [15:0] ramdata_in_ext = ramdata_in_kick;
`endif

/* ======================================================================================== */

`ifdef ENABLE_AT_MODEM
// bridge between the serial port of paula and the virtual AT modem in the
// FPGA Companion (byte stream via sysctrl port commands)
wire [14:0] at_serper;
wire        at_rbf;
wire        at_hold;
wire        at_rxd;

uart_port uart_port (
  .clk                 ( clk_sys ),
  .clk7_en             ( clk7_en ),
  .reset               ( reset_d ),

  .serper              ( at_serper ),
  .rbf                 ( at_rbf ),
  .txd                 ( uart_tx ),
  .rxd                 ( at_rxd ),
  .hold                ( at_hold ),

  .serial_status       ( serial_status ),
  .serial_tx_available ( serial_tx_available ),
  .serial_tx_strobe    ( serial_tx_strobe ),
  .serial_tx_data      ( serial_tx_data ),
  .serial_rx_available ( serial_rx_available ),
  .serial_rx_strobe    ( serial_rx_strobe ),
  .serial_rx_data      ( serial_rx_data )
);
`endif

minimig minimig
(
	//m68k pins
	.cpu_address  (chip_addr        ), // M68K address bus
	.cpu_data     (chip_dout        ), // M68K data bus
	.cpudata_in   (chip_din         ), // M68K data in
	._cpu_ipl     (chip_ipl         ), // M68K interrupt request
	._cpu_as      (chip_as          ), // M68K address strobe
	._cpu_uds     (chip_uds         ), // M68K upper data strobe
	._cpu_lds     (chip_lds         ), // M68K lower data strobe
	.cpu_r_w      (chip_rw          ), // M68K read / write
	._cpu_dtack   (chip_dtack       ), // M68K data acknowledge
	._cpu_reset   (cpu_rst          ), // M68K reset
	._cpu_reset_in(cpu_nrst_out     ), // M68K reset out
	.nmi_addr     (cpu_nmi_addr     ), // M68K NMI address
	.ovr          (                 ), // M68K NMI address decoding override

        .memory_config ({memory_config[7:4], slowram_config, memory_config[1:0]}), // effective RAM sizes
        .chipset_config(chipset_config  ), 
        .floppy_config (floppy_config   ), 
`ifdef ENABLE_IDE
        .ide_config    (ide_config      ), 
`endif
 
	//sram pins
	.ram_data     (ram_data         ), // SRAM data bus
	.ramdata_in   (ramdata_in_ext   ), // SRAM data bus in
	.ram_address  (ram_address      ), // SRAM address bus
	._ram_bhe     (_ram_bhe         ), // SRAM upper byte select
	._ram_ble     (_ram_ble         ), // SRAM lower byte select
	._ram_we      (_ram_we          ), // SRAM write enable
	._ram_oe      (_ram_oe          ), // SRAM output enable
	.chip48       (chip48           ), // big chipram read
	.refresh      (refresh          ), // current bus cycle is refresh

	//system  pins
	.rst_ext      (reset_d          ), // reset from ctrl block
	.rst_out      (                 ), // minimig reset status
	.clk          (clk_sys          ), // output clock c1 ( 28.687500MHz)
	.clk7_en      (clk7_en          ), // 7MHz clock enable
	.clk7n_en     (clk7n_en         ), // 7MHz negedge clock enable
	.c1           (c1               ), // clk28m clock domain signal synchronous with clk signal
	.c3           (c3               ), // clk28m clock domain signal synchronous with clk signal delayed by 90 degrees
	.cck          (cck              ), // colour clock output (3.54 MHz)
	.eclk         (eclk             ), // 0.709379 MHz clock enable output (clk domain pulse)
        .ovl          (ovl              ),   
`ifdef QSPI_KICKSTART
        .kick_nrdy    (kick_nrdy        ),
`endif

	//rs232 pins
`ifdef ENABLE_AT_MODEM
	.rxd          (at_rxd           ), // RS232 receive (from AT modem bridge)
	.txd          (uart_tx          ), // RS232 send
	.uart_serper  (at_serper        ),
	.uart_rbf     (at_rbf           ),
	.uart_hold    (at_hold          ),
`else
	.rxd          (uart_rx          ), // RS232 receive
	.txd          (uart_tx          ), // RS232 send
`endif
	.cts          (1'b0             ), // RS232 clear to send (0=ready to receive)
	.rts          (                 ), // RS232 request to send
	.dtr          (                 ), // RS232 Data Terminal Ready
	.dsr          (1'b1             ), // RS232 Data Set Ready (1=ready)
	.cd           (1'b1             ), // RS232 Carrier Detect (1=carrier detected)
	.ri           (1'b1             ), // RS232 Ring Indicator (1=idle/not ringing)

	//I/O
	._joy1        (~JOY0            ), // joystick 1 [fire4,fire3,fire2,fire,up,down,left,right] (default mouse port)
	._joy2        (~JOY1            ), // joystick 2 [fire4,fire3,fire2,fire,up,down,left,right] (default joystick port)
	._joy3        (~JOY2            ), // joystick 3 [fire4,fire3,fire2,fire,up,down,left,right]
	._joy4        (~JOY3            ), // joystick 4 [fire4,fire3,fire2,fire,up,down,left,right]
	.joya1        (JOYA0            ),
	.joya2        (JOYA1            ),
	.mouse_btn    (mouse_buttons    ), // mouse buttons
	.kbd_mouse_data (kbd_mouse_data ), // mouse direction data, keycodes
	.kbd_mouse_type (kbd_mouse_type ), // type of data
	.kms_level    (kbd_mouse_level  ),
	.keyboard_ack (keyboard_ack     ),
	.pwr_led      (pwr_led_bright   ), // power led
	.fdd_led      (fdd_led          ),
	.fdd_step_n   (fdd_step_n       ),
`ifdef ENABLE_RTC
	.rtc          (rtc              ),
`endif

	//video
	._hsync       (hs_in            ), // horizontal sync
	._vsync       (vs_in            ), // vertical sync
	._csync       (                 ), // composite sync
	.field1       (                 ),
	.lace         (interlace        ),
	.long_frame   (long_frame       ),
	.display_pal  (display_pal      ),
	.native_timing(native_timing    ),
	.red          (red              ), // red
	.green        (green            ), // green
	.blue         (blue             ), // blue
	.hblank       (hbl              ),
	.vblank       (vbl              ),
	.res          (res              ),
        .htotal       (htotal           ),
        .ce_pix       (                 ),

	//audio
	.ldata        (audio_left       ), // left DAC data
	.rdata        (audio_right      ), // right DAC data
	.ldata_okk    (                 ), // 9bit
	.rdata_okk    (                 ), // 9bit

	//user i/o
	.cpucfg       (cpucfg ), // CPU config

`ifdef ENABLE_IDE
	.hdd_led      ( hdd_led         ),
	.ide_fast     (                 ),
	.ide_ext_irq  ( 1'b0            ),
	.ide_ena      (                 ),
	.ide_req      ( ide_request     ),
	.ide_address  ( ide_address     ),
	.ide_write    ( ide_write       ),
	.ide_writedata( ide_writedata   ),
	.ide_read     ( ide_read        ),
	.ide_readdata ( ide_readdata    ),
`endif
        // sd card interface for floppy disk emulation
        .sdc_img_mounted    ( sdc_img_mounted[3:0]  ),
        .sdc_img_size       ( sdc_img_size[31:0]    ),  // length of image file
        .sdc_rd             ( sdc_rd_fdc            ),
        .sdc_wr             ( sdc_wr_fdc            ),
        .sdc_sector         ( sdc_sector_fdc        ),
        .sdc_busy           ( sdc_busy_fdc          ),
        .sdc_done           ( sdc_done_fdc          ),
	.sdc_byte_in_strobe ( sdc_byte_in_strobe_fdc ),
	.sdc_byte_addr      ( sdc_byte_addr         ),
	.sdc_byte_in_data   ( sdc_byte_in_data      ),
 	.sdc_byte_out_data  ( sdc_byte_out_data_fdc ) 
);

Amber AMBER
(
	.clk28m(clk_sys),
	.lr_filter(video_config[3:2]),	//interpolation filters settings for low resolution
	.hr_filter(video_config[3:2]),	//interpolation filters settings for high resolution
	.scanline(video_config[1:0]),	//scanline effect enable
	.htotal(htotal[8:1]),		//video line length
	.hires(res[0]),			//display is in hires mode (from bplcon0)
	.dblscan(native_timing[31:24] == 8'd0),
	.red_in(r_in), 			//red componenent video in
	.green_in(g_in),  		//green component video in
	.blue_in(b_in),			//blue component video in
	._hsync_in(hs_in),		//horizontal synchronisation in
	._vsync_in(vs_in),		//vertical synchronisation in
	.red_out(r), 		        //red componenent video out
	.green_out(g),  	        //green component video out
	.blue_out(b),		        //blue component video out
	._hsync_out(hs),		//horizontal synchronisation out
	._vsync_out(vs)			//vertical synchronisation out
 );
    
endmodule
`ifndef GATEMATE
 `ifndef LATTICE
  `default_nettype wire
 `endif
`endif
// vim:ts=3 sw=3 tw=120 et
