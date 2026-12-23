// Generated from the NORTH ROM extract. Do not edit by hand.
// Page 0: constants, a 67-bit word and a signed 16-bit exponent field per
// selector; undefined selectors read zero. Pages 1-3: the atan, log and gain
// coefficient tables; the selector saturates at the last entry.
module m68881_north (
	input  wire [6:0]  sel,
	input  wire [1:0]  page,
	output logic [66:0] raw,
	output logic [15:0] exp
);

	logic [66:0] word, coef;

	always_comb begin
		case (sel)
			7'd0: begin word = 67'h3243f6a8885a308d3; exp = 16'h0000; end
			7'd1: begin word = 67'h7f000341000000000; exp = 16'h8000; end
			7'd2: begin word = 67'h7fe00281c00000000; exp = 16'h0000; end
			7'd3: begin word = 67'h1fffffffc00000000; exp = 16'h6000; end
			7'd4: begin word = 67'h3fffffffffffffffc; exp = 16'hc000; end
			7'd5: begin word = 67'h3ffffffffffffe000; exp = 16'hfc00; end
			7'd6: begin word = 67'h3fffffc0000000000; exp = 16'hff80; end
			7'd7: begin word = 67'h7b2ec6ce000000000; exp = 16'h4000; end
			7'd8: begin word = 67'h00078000000000000; exp = 16'h3fff; end
			7'd9: begin word = 67'h00038000000000000; exp = 16'h03ff; end
			7'd10: begin word = 67'h00018000000000000; exp = 16'h007f; end
			7'd11: begin word = 67'h268826a13ef3fde62; exp = 16'hfffd; end
			7'd12: begin word = 67'h2b7e151628aed2a6a; exp = 16'h0000; end
			7'd13: begin word = 67'h2e2a8eca5705fc2ef; exp = 16'hffff; end
			7'd14: begin word = 67'h3796f62a4dca1c654; exp = 16'hfffd; end
			7'd15: begin word = 67'h00000000000000000; exp = 16'hc000; end
			7'd48: begin word = 67'h2c5c85fdf473de6af; exp = 16'hfffe; end
			7'd49: begin word = 67'h24d763776aaa2b05b; exp = 16'h0000; end
			7'd50: begin word = 67'h20000000000000000; exp = 16'hffff; end
			7'd51: begin word = 67'h28000000000000000; exp = 16'h0002; end
			7'd52: begin word = 67'h32000000000000000; exp = 16'h0005; end
			7'd53: begin word = 67'h27100000000000000; exp = 16'h000c; end
			7'd54: begin word = 67'h2faf0800000000000; exp = 16'h0019; end
			7'd55: begin word = 67'h2386f26fc10000000; exp = 16'h0034; end
			7'd56: begin word = 67'h27716b6a0adc2d677; exp = 16'h0069; end
			7'd57: begin word = 67'h309e07d27ff3e9b55; exp = 16'h00d3; end
			7'd58: begin word = 67'h24ee91f2603a6337f; exp = 16'h01a8; end
			7'd59: begin word = 67'h2a9fbafee77e77a37; exp = 16'h0351; end
			7'd60: begin word = 67'h38c6682ba983a471b; exp = 16'h06a3; end
			7'd61: begin word = 67'h325d9d61a05d4305d; exp = 16'h0d48; end
			7'd62: begin word = 67'h27a2ced7714f57793; exp = 16'h1a92; end
			7'd63: begin word = 67'h31181480a28825e6b; exp = 16'h3525; end
			default: begin word = 67'h0; exp = 16'h0; end
		endcase
	end

	always_comb begin
		coef = 67'h0;
		case (page)
			2'd1: case ((sel > 7'd31) ? 7'd31 : sel)
				7'd0: coef = 67'h66de04abbbd2e7b96;
				7'd1: coef = 67'h625398fa9e44b0975;
				7'd2: coef = 67'h60a48a06d37f229d5;
				7'd3: coef = 67'h602a456553d09239a;
				7'd4: coef = 67'h600aa448d30216392;
				7'd5: coef = 67'h6002aa445689db57b;
				7'd6: coef = 67'h6000aaa4448d65488;
				7'd7: coef = 67'h60002aaa444568d2f;
				7'd8: coef = 67'h60000aaaa44448d68;
				7'd9: coef = 67'h600002aaaa4444568;
				7'd10: coef = 67'h600000aaaaa444448;
				7'd11: coef = 67'h6000002aaaaa44444;
				7'd12: coef = 67'h6000000aaaaaa4444;
				7'd13: coef = 67'h60000002aaaaaa444;
				7'd14: coef = 67'h60000000aaaaaaa44;
				7'd15: coef = 67'h600000002aaaaaaa4;
				7'd16: coef = 67'h600000000aaaaaaaa;
				7'd17: coef = 67'h6000000002aaaaaaa;
				7'd18: coef = 67'h6000000000aaaaaaa;
				7'd19: coef = 67'h60000000002aaaaaa;
				7'd20: coef = 67'h60000000000aaaaaa;
				7'd21: coef = 67'h600000000002aaaaa;
				7'd22: coef = 67'h600000000000aaaaa;
				7'd23: coef = 67'h6000000000002aaaa;
				7'd24: coef = 67'h6000000000000aaaa;
				7'd25: coef = 67'h60000000000002aaa;
				7'd26: coef = 67'h60000000000000aaa;
				7'd27: coef = 67'h600000000000002aa;
				7'd28: coef = 67'h600000000000000aa;
				7'd29: coef = 67'h6000000000000002a;
				7'd30: coef = 67'h6000000000000000a;
				7'd31: coef = 67'h60000000000000002;
				default: ;
			endcase
			2'd2: case ((sel > 7'd63) ? 7'd63 : sel)
				7'd0: coef = 67'h69d1bd0105c610ca8;
				7'd1: coef = 67'h660cdc134067b40d4;
				7'd2: coef = 67'h637008386565de53d;
				7'd3: coef = 67'h61d8f891d50d1a161;
				7'd4: coef = 67'h60f5cf3fee9d599e8;
				7'd5: coef = 67'h607d64f187ccffb30;
				7'd6: coef = 67'h603f574f03fc1c306;
				7'd7: coef = 67'h601fd594ef987703c;
				7'd8: coef = 67'h600ff55d4ef43fb5f;
				7'd9: coef = 67'h6007fd5654ef19875;
				7'd10: coef = 67'h6003ff55754ef043f;
				7'd11: coef = 67'h6001ffd55954eef99;
				7'd12: coef = 67'h6000fff555d54eef4;
				7'd13: coef = 67'h60007ffd556554eef;
				7'd14: coef = 67'h60003fff5557554ee;
				7'd15: coef = 67'h60001fffd5559554e;
				7'd16: coef = 67'h60000ffff5555d554;
				7'd17: coef = 67'h600007fffd5556555;
				7'd18: coef = 67'h600003ffff5555755;
				7'd19: coef = 67'h600001ffffd555595;
				7'd20: coef = 67'h600000fffff55555d;
				7'd21: coef = 67'h6000007ffffd55556;
				7'd22: coef = 67'h6000003fffff55555;
				7'd23: coef = 67'h6000001fffffd5555;
				7'd24: coef = 67'h6000000ffffff5555;
				7'd25: coef = 67'h60000007fffffd555;
				7'd26: coef = 67'h60000003ffffff555;
				7'd27: coef = 67'h60000001ffffffd55;
				7'd28: coef = 67'h60000000fffffff55;
				7'd29: coef = 67'h600000007ffffffd5;
				7'd30: coef = 67'h600000003fffffff5;
				7'd31: coef = 67'h600000001fffffffd;
				7'd32: coef = 67'h600000000ffffffff;
				7'd33: coef = 67'h6000000007fffffff;
				7'd34: coef = 67'h6000000003fffffff;
				7'd35: coef = 67'h6000000001fffffff;
				7'd36: coef = 67'h6000000000fffffff;
				7'd37: coef = 67'h60000000007ffffff;
				7'd38: coef = 67'h60000000003ffffff;
				7'd39: coef = 67'h60000000001ffffff;
				7'd40: coef = 67'h60000000000ffffff;
				7'd41: coef = 67'h600000000007fffff;
				7'd42: coef = 67'h600000000003fffff;
				7'd43: coef = 67'h600000000001fffff;
				7'd44: coef = 67'h600000000000fffff;
				7'd45: coef = 67'h6000000000007ffff;
				7'd46: coef = 67'h6000000000003ffff;
				7'd47: coef = 67'h6000000000001ffff;
				7'd48: coef = 67'h6000000000000ffff;
				7'd49: coef = 67'h60000000000007fff;
				7'd50: coef = 67'h60000000000003fff;
				7'd51: coef = 67'h60000000000001fff;
				7'd52: coef = 67'h60000000000000fff;
				7'd53: coef = 67'h600000000000007ff;
				7'd54: coef = 67'h600000000000003ff;
				7'd55: coef = 67'h600000000000001ff;
				7'd56: coef = 67'h600000000000000ff;
				7'd57: coef = 67'h6000000000000007f;
				7'd58: coef = 67'h6000000000000003f;
				7'd59: coef = 67'h6000000000000001f;
				7'd60: coef = 67'h6000000000000000f;
				7'd61: coef = 67'h60000000000000007;
				7'd62: coef = 67'h60000000000000003;
				7'd63: coef = 67'h60000000000000001;
				default: ;
			endcase
			2'd3: case ((sel > 7'd31) ? 7'd31 : sel)
				7'd0: coef = 67'h6c91624af79434b31;
				7'd1: coef = 67'h6484d49d3107d922a;
				7'd2: coef = 67'h61467100295e2596e;
				7'd3: coef = 67'h60545e26e3cfbccd2;
				7'd4: coef = 67'h601545bd000a010ec;
				7'd5: coef = 67'h6005545b38650e609;
				7'd6: coef = 67'h60015545b125f93b3;
				7'd7: coef = 67'h600055545b08dc4b0;
				7'd8: coef = 67'h6000155545b067b59;
				7'd9: coef = 67'h60000555545b05e32;
				7'd10: coef = 67'h600001555545b05be;
				7'd11: coef = 67'h6000005555545b05c;
				7'd12: coef = 67'h60000015555545b06;
				7'd13: coef = 67'h600000055555545b1;
				7'd14: coef = 67'h6000000155555545c;
				7'd15: coef = 67'h60000000555555546;
				7'd16: coef = 67'h60000000155555555;
				7'd17: coef = 67'h60000000055555556;
				7'd18: coef = 67'h60000000015555556;
				7'd19: coef = 67'h60000000005555556;
				7'd20: coef = 67'h60000000001555556;
				7'd21: coef = 67'h60000000000555556;
				7'd22: coef = 67'h60000000000155556;
				7'd23: coef = 67'h60000000000055556;
				7'd24: coef = 67'h60000000000015556;
				7'd25: coef = 67'h60000000000005556;
				7'd26: coef = 67'h60000000000001556;
				7'd27: coef = 67'h60000000000000556;
				7'd28: coef = 67'h60000000000000156;
				7'd29: coef = 67'h60000000000000056;
				7'd30: coef = 67'h60000000000000016;
				7'd31: coef = 67'h60000000000000006;
				default: ;
			endcase
			default: ;
		endcase
	end

	assign raw = (page == 2'd0) ? word : coef;

endmodule
