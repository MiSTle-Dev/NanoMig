/*
    osd_u8g2.v

    on-screen-display using a memory layout that matches the
    one of 128x64 OLED displays and is thus supported by u8g2
  */

module osd_u8g2 (
  input wire       clk,
  input wire       reset,

  input wire       data_in_strobe,
  input wire       data_in_start,
  input wire [7:0] data_in,

  input wire [5:0] r_in,
  input wire [5:0] g_in,
  input wire [5:0] b_in,

  output wire [5:0] r_out,
  output wire [5:0] g_out,
  output wire [5:0] b_out,

  input wire       pixel_clk,
  input wire       pixel_reset,
  input wire       pixel_request,
  input wire       frame_request
);

// The HDMI window is 272 pixels wide, including border and shadow.
localparam [8:0] LAST_X = 9'd271;

reg [8:0] x;
reg [7:0] y;

wire signed [11:0] hpos = (frame_request ? 12'sd0 : $signed({3'b0, x})) - 12'sd4;
wire signed [10:0] vpos = (frame_request ? 11'sd0 : $signed({3'b0, y})) - 11'sd4;

// Each request advances the bitmap by one output pixel. The frame request
// accompanies the first pixel of the first row of the window.
always @(posedge pixel_clk) begin
    if (pixel_reset) begin
        x <= 9'd0;
        y <= 8'd0;
    end else if (frame_request) begin
        x <= 9'd1;
        y <= 8'd0;
    end else if (pixel_request) begin
        if (x == LAST_X) begin
            x <= 9'd0;
            y <= y + 8'd1;
        end else begin
            x <= x + 9'd1;
        end
    end
end

osd_u8g2_render #(.SYNC_ENABLE(1'b1)) render (
    .clk(clk), .reset(reset),
    .data_in_strobe(data_in_strobe), .data_in_start(data_in_start), .data_in(data_in),
    .video_clk(pixel_clk), .pixel_reset(pixel_reset),
    .draw_pixel(pixel_request && !pixel_reset), .hpos(hpos), .vpos(vpos),
    .r_in(r_in), .g_in(g_in), .b_in(b_in),
    .r_out(r_out), .g_out(g_out), .b_out(b_out)
);

endmodule

module osd_u8g2_render #(
    parameter SYNC_ENABLE = 1'b0
) (
    input wire               clk,
    input wire               reset,
    input wire               data_in_strobe,
    input wire               data_in_start,
    input wire [7:0]         data_in,
    input wire               video_clk,
    input wire               pixel_reset,
    input wire               draw_pixel,
    input wire signed [11:0] hpos,
    input wire signed [10:0] vpos,
    input wire [5:0]         r_in,
    input wire [5:0]         g_in,
    input wire [5:0]         b_in,
    output wire [5:0]        r_out,
    output wire [5:0]        g_out,
    output wire [5:0]        b_out
);

localparam integer BITMAP_WIDTH = 256;
localparam integer BITMAP_HEIGHT = 128;

localparam integer BORDER = 4;
localparam integer SHADOW = 8;

// OSD is enabled and visible
reg enabled;
wire video_enabled;

generate
    if (SYNC_ENABLE) begin : enable_cdc
        (* ASYNC_REG = "TRUE" *) reg [1:0] enabled_sync;
        assign video_enabled = enabled_sync[1];
        always @(posedge video_clk) begin
            if (pixel_reset)
                enabled_sync <= 2'b00;
            else
                enabled_sync <= {enabled_sync[0], enabled};
        end
    end else begin : enable_direct
        assign video_enabled = enabled;
    end
endgenerate

// -------------------------- OSD painting -------------------------------

// OSD is active on current pixel, the shadow is active or the text area is active
reg  active, tactive;

// disabling the shadow saves some LUTs
`ifndef OSD_NO_SHADOW
reg sactive;
`else
wire sactive = 1'b0;
`endif

wire	   osd_pix;
wire [5:0] osd_pix_col;

// background shines through less where "shadow" is active
wire [5:0] osd_r = (tactive && osd_pix)?osd_pix_col:sactive?{4'b0000, r_in[5:4]}:{3'b000, r_in[5:3]};
wire [5:0] osd_g = (tactive && osd_pix)?osd_pix_col:sactive?{4'b0000, g_in[5:4]}:{3'b000, g_in[5:3]};
wire [5:0] osd_b = (tactive && osd_pix)?osd_pix_col:sactive?{4'b0100, b_in[5:4]}:{3'b010, b_in[5:3]};

// draw active osd, add some shadow to those parts outside osd
// that are covered by shadow
assign r_out = !video_enabled?r_in:active?osd_r:sactive?{1'b0, r_in[5:1]}:r_in;
assign g_out = !video_enabled?g_in:active?osd_g:sactive?{1'b0, g_in[5:1]}:g_in;
assign b_out = !video_enabled?b_in:active?osd_b:sactive?{1'b0, b_in[5:1]}:b_in;

always @(posedge video_clk) begin
   active <= draw_pixel && hpos >= 12'(-BORDER) && hpos < 12'(BITMAP_WIDTH + BORDER) &&
             vpos >= 11'(-BORDER) && vpos < 11'(BITMAP_HEIGHT + BORDER);
   tactive <= draw_pixel && hpos >= 0 && hpos < 12'(BITMAP_WIDTH) &&
              vpos >= 0 && vpos < 11'(BITMAP_HEIGHT);
`ifndef OSD_NO_SHADOW
   sactive <= draw_pixel && hpos >= 12'(SHADOW - BORDER) && hpos < 12'(BITMAP_WIDTH + BORDER + SHADOW) &&
              vpos >= 11'(SHADOW - BORDER) && vpos < 11'(BITMAP_HEIGHT + BORDER + SHADOW);
`endif
end

// 1024 bytes = 8192 pixels = 128 x 64 pixels
reg [7:0] buffer [1024];

// external data interface to write to buffer
reg [9:0] data_cnt;
reg [7:0] command;
reg data_addr_state;

always @(posedge clk) begin
    if(reset) begin
        enabled <= 1'b0;

    end else begin

      if(data_in_strobe) begin
        if(data_in_start) begin
            command <= data_in;
            data_addr_state <= 1'b1;
            data_cnt <= 10'd0;
        end else begin
            data_addr_state <= 1'b0;

            // OSD command 1: enabled (show) or disable (hide) OSD
            if((command == 8'd1) && data_addr_state)
                enabled <= data_in[0];   // en/disable

            // OSD command 2: display data for give tile
            if(command == 8'd2) begin
                if(data_addr_state)
                    data_cnt <= { data_in[6:0], 3'b000 };
                else begin
                    buffer[data_cnt] <= data_in;
                    data_cnt <= data_cnt + 10'd1;
                end
            end
         end
      end
   end
end

reg [7:0] buffer_byte;
reg [2:0] bitmap_bit;
assign osd_pix = buffer_byte[bitmap_bit];
always @(posedge video_clk) begin
    buffer_byte <= buffer[{vpos[6:4], hpos[7:1]}];
    bitmap_bit <= vpos[3:1];
end

assign osd_pix_col = 6'd63;

endmodule

// Legacy timing for LCD and board tops that supply HS/VS.
module osd_u8g2_lcd (
    input wire       clk,
    input wire       reset,
    input wire       data_in_strobe,
    input wire       data_in_start,
    input wire [7:0] data_in,
    input wire       hs,
    input wire       vs,
    input wire [5:0] r_in,
    input wire [5:0] g_in,
    input wire [5:0] b_in,
    output wire [5:0] r_out,
    output wire [5:0] g_out,
    output wire [5:0] b_out
);
reg vsD, hsD;
reg [10:0] hcnt, scr_width;
reg [9:0] vcnt, scr_height;

wire [10:0] hstart = {1'b0, scr_width[10:1]} - 11'd128;
wire [9:0] vstart = {1'b0, scr_height[9:1]} - 10'd64;
wire signed [11:0] hpos = $signed({1'b0, hcnt}) - $signed({1'b0, hstart}) + 12'sd1;
wire signed [10:0] vpos = $signed({1'b0, vcnt}) - $signed({1'b0, vstart});

always @(posedge clk) begin
   // ---- hsync processing -----
   hsD <= hs;

   // end of hsync, rising edge
   if(hs && !hsD) begin
      scr_width <= hcnt;
      hcnt <= 0;
   end else
     hcnt <= hcnt + 11'd1;

   if(hs && !hsD) begin
      // ---- vsync processing -----
      vsD <= vs;
      // begin of vsync, falling edge
      if(!vs && vsD) begin
         scr_height <= vcnt;
         vcnt <= 0;
      end else
        vcnt <= vcnt + 10'd1;
   end
end

osd_u8g2_render render (
    .clk(clk), .reset(reset),
    .data_in_strobe(data_in_strobe), .data_in_start(data_in_start), .data_in(data_in),
    .video_clk(clk), .pixel_reset(reset), .draw_pixel(1'b1), .hpos(hpos), .vpos(vpos),
    .r_in(r_in), .g_in(g_in), .b_in(b_in),
    .r_out(r_out), .g_out(g_out), .b_out(b_out)
);

endmodule
