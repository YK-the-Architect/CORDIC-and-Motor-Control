// atan(2^-i) table, computed offline in double precision and rounded to the lane format.
//
// atan(2^-i) in binary angle units, for i = 0 to ITER - 1:
//   atan_out[i] = round(atan(2^-i) / 360 deg * 2^ANGLE_BITS)
// The constants are stored with 48 bits per full turn and rounded to
// ANGLE_BITS here with integer math only, so the table synthesizes.
module atan_rom #(
  parameter int WIDTH      = 16,     // width of each entry (the z lane width)
  parameter int ITER       = 16,
  parameter int ANGLE_BITS = WIDTH   // 2^ANGLE_BITS = 360 degrees
)(
  output logic [WIDTH-1:0] atan_out [ITER]
);

  localparam int MASTER = 48;

  // atan(2^-i) with 2^48 = 360 degrees
  function automatic logic [MASTER-1:0] atan_turns(input int i);
    case (i)
       0: atan_turns = 48'd35184372088832;   // atan(2^-0) = 45.0000000000 deg
       1: atan_turns = 48'd20770547670515;   // atan(2^-1) = 26.5650511771 deg
       2: atan_turns = 48'd10974586953444;   // atan(2^-2) = 14.0362434679 deg
       3: atan_turns = 48'd5570871696862;   // atan(2^-3) = 7.1250163489 deg
       4: atan_turns = 48'd2796246208089;   // atan(2^-4) = 3.5763343750 deg
       5: atan_turns = 48'd1399486241028;   // atan(2^-5) = 1.7899106082 deg
       6: atan_turns = 48'd699913886760;   // atan(2^-6) = 0.8951737102 deg
       7: atan_turns = 48'd349978300884;   // atan(2^-7) = 0.4476141709 deg
       8: atan_turns = 48'd174991820497;   // atan(2^-8) = 0.2238105004 deg
       9: atan_turns = 48'd87496244017;   // atan(2^-9) = 0.1119056771 deg
      10: atan_turns = 48'd43748163730;   // atan(2^-10) = 0.0559528919 deg
      11: atan_turns = 48'd21874087080;   // atan(2^-11) = 0.0279764526 deg
      12: atan_turns = 48'd10937044192;   // atan(2^-12) = 0.0139882271 deg
      13: atan_turns = 48'd5468522177;   // atan(2^-13) = 0.0069941137 deg
      14: atan_turns = 48'd2734261099;   // atan(2^-14) = 0.0034970569 deg
      15: atan_turns = 48'd1367130551;   // atan(2^-15) = 0.0017485284 deg
      16: atan_turns = 48'd683565276;   // atan(2^-16) = 0.0008742642 deg
      17: atan_turns = 48'd341782638;   // atan(2^-17) = 0.0004371321 deg
      18: atan_turns = 48'd170891319;   // atan(2^-18) = 0.0002185661 deg
      19: atan_turns = 48'd85445659;   // atan(2^-19) = 0.0001092830 deg
      20: atan_turns = 48'd42722830;   // atan(2^-20) = 0.0000546415 deg
      21: atan_turns = 48'd21361415;   // atan(2^-21) = 0.0000273208 deg
      22: atan_turns = 48'd10680707;   // atan(2^-22) = 0.0000136604 deg
      23: atan_turns = 48'd5340354;   // atan(2^-23) = 0.0000068302 deg
      24: atan_turns = 48'd2670177;   // atan(2^-24) = 0.0000034151 deg
      25: atan_turns = 48'd1335088;   // atan(2^-25) = 0.0000017075 deg
      26: atan_turns = 48'd667544;   // atan(2^-26) = 0.0000008538 deg
      27: atan_turns = 48'd333772;   // atan(2^-27) = 0.0000004269 deg
      28: atan_turns = 48'd166886;   // atan(2^-28) = 0.0000002134 deg
      29: atan_turns = 48'd83443;   // atan(2^-29) = 0.0000001067 deg
      30: atan_turns = 48'd41722;   // atan(2^-30) = 0.0000000534 deg
      31: atan_turns = 48'd20861;   // atan(2^-31) = 0.0000000267 deg
      default: atan_turns = '0;
    endcase
  endfunction

  // round to ANGLE_BITS: add half an output LSB, then drop the extra bits
  function automatic logic [WIDTH-1:0] atan_entry(input int i);
    logic [MASTER:0] v;
    v = {1'b0, atan_turns(i)} + ((MASTER+1)'(1) << (MASTER - ANGLE_BITS - 1));
    return WIDTH'(v >> (MASTER - ANGLE_BITS));
  endfunction

  for (genvar i = 0; i < ITER; i++) begin : g_entry
    assign atan_out[i] = atan_entry(i);
  end

  // elaboration-time checks
  initial begin
    if (ITER > 32) $error("atan_rom: ITER = %0d, the table has 32 entries", ITER);
    if (ANGLE_BITS >= MASTER) $error("atan_rom: ANGLE_BITS must be below %0d", MASTER);
  end

endmodule
