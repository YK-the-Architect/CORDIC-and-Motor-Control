// iterative_ref_model.sv : reference model + checker for cordic_ss.
//
// Watches the interface. When a start is taken (start && ready on a clock edge) it
// remembers the inputs. When out_valid comes back it works out the right answer with
// real math ($sin, $cos, $atan2, ...) and compares the DUT outputs, within TOL LSBs.
//
// Number formats (same as the rest of the project):
//   x, y : Q2.(W-2)                    1.0 = 2^(W-2), range [-2, 2)
//   z    : circular -> binary angle    2^W = 360 deg (wraps)
//          linear   -> Q1.(W-1)        1.0 = 2^(W-1), range [-1, 1)
//
// The four modes ({mode_cl, mode_rv}):
//   00 circular rotation  : (x, y) rotated by z,      z -> 0
//   01 circular vectoring : x = |(x, y)|, y -> 0,     z = z + atan2(y, x)
//   10 linear rotation    : y = y + x * z (multiply), z -> 0
//   11 linear vectoring   : z = z + y / x (divide),   y -> 0   (needs |y| < |x|, else ovf)

module cordic_ref_model #(
  parameter int  W   = 16,
  parameter real TOL = 2.0          // allowed error in LSBs
) (
  cordic_if.mon vif
);

  localparam real PI   = 3.14159265358979323846;
  localparam real QXY  = real'(1 << (W - 2));
  localparam real QZL  = real'(1 << (W - 1));
  localparam real TURN = real'(1 << W);
  localparam int  WMAX = (1 << (W - 1)) - 1;
  localparam int  WMIN = -(1 << (W - 1));

  // ---------------------------------------------------------------- bookkeeping
  bit    verbose = 0;               // 1: print every result, not just failures
  int    n_ops = 0;                 // results checked
  int    n_chk = 0, n_err = 0;      // all checks
  int    t_chk = 0, t_err = 0;      // checks in the current test
  int    tests_run = 0, tests_failed = 0;
  string cur_test = "";

  function void begin_test(string name);
    cur_test = name; t_chk = 0; t_err = 0;
  endfunction

  function void end_test();
    $display("%s  %-38s %5d checks, %0d failed", t_err ? "FAIL" : "PASS", cur_test, t_chk, t_err);
    tests_run++;
    if (t_err) tests_failed++;
  endfunction

  // one check: count it, print it if it failed
  function void note(bit ok, string msg);
    n_chk++; t_chk++;
    if (!ok) begin
      n_err++; t_err++;
      $display("  ** FAIL [%s] t=%0t : %s", cur_test, $time, msg);
    end else if (verbose)
      $display("     ok   [%s] %s", cur_test, msg);
  endfunction

  function void report();
    $display("------------------------------------------------------------");
    $display("%0d tests, %0d failed | %0d results checked | %0d checks, %0d failed",
             tests_run, tests_failed, n_ops, n_chk, n_err);
    $display("%s", n_err == 0 ? "*** ALL TESTS PASSED ***" : "*** TESTS FAILED ***");
    $display("------------------------------------------------------------");
  endfunction

  // ---------------------------------------------------------------- helpers
  function automatic real fabs(real v); return v < 0 ? -v : v; endfunction

  function automatic real clamp(real v);
    if (v > WMAX) return WMAX;
    if (v < WMIN) return WMIN;
    return v;
  endfunction

  // angle difference folded into [-TURN/2, TURN/2)
  function automatic real wrap(real d);
    while (d >=  TURN / 2) d -= TURN;
    while (d <  -TURN / 2) d += TURN;
    return d;
  endfunction

  // Compare one saturating output. exp is the ideal code (may be out of range).
  // Also says whether this output must saturate (ovf = 1) or is too close to the
  // rail to tell (ovf could go either way).
  function automatic bit lane_ok(int got, real exp, inout bit must_ovf, inout bit maybe_ovf);
    if (exp > WMAX + TOL || exp < WMIN - TOL)      must_ovf  = 1;
    else if (exp > WMAX - TOL || exp < WMIN + TOL) maybe_ovf = 1;
    return fabs(got - clamp(exp)) <= TOL;
  endfunction

  // ---------------------------------------------------------------- the model
  // Works out the expected outputs and checks the DUT result against them.
  function void check(bit cl, bit rv, int xi, int yi, int zi,
                      int xo, int yo, int zo, bit of);
    real   x0, y0, th, mag, ex, ey, ez;
    bit    z_angle, chk_z, ok_x, ok_y, ok_z, must, maybe;
    string mname, info;

    x0 = xi / QXY;  y0 = yi / QXY;
    z_angle = !cl;  chk_z = 1;  must = 0;  maybe = 0;

    case ({cl, rv})
      2'b00: begin  // circular rotation
        mname = "ROT";
        th = zi / TURN * 2.0 * PI;
        ex = (x0 * $cos(th) - y0 * $sin(th)) * QXY;
        ey = (x0 * $sin(th) + y0 * $cos(th)) * QXY;
        ez = 0;
      end
      2'b01: begin  // circular vectoring
        mname = "VEC";
        mag = $sqrt(x0 * x0 + y0 * y0);
        ex  = mag * QXY;
        ey  = 0;
        if (xi == 0 && yi == 0) ez = zi;   // zero vector: angle is held at z_in
        else                    ez = zi + $atan2(y0, x0) / (2.0 * PI) * TURN;
        // a tiny vector has no well defined angle at this resolution
        chk_z = (mag >= 0.25) || (xi == 0 && yi == 0);
      end
      2'b10: begin  // linear rotation: multiply
        mname = "MUL";
        ex = xi;
        ey = (y0 + x0 * (zi / QZL)) * QXY;
        ez = 0;
      end
      2'b11: begin  // linear vectoring: divide
        mname = "DIV";
        // |y| >= |x| (this includes x = 0) has no answer in z's range: only ovf matters
        if ((yi < 0 ? -yi : yi) >= (xi < 0 ? -xi : xi)) begin
          note(of == 1, $sformatf("DIV out of range x=%0d y=%0d: expected ovf=1, got %0d", xi, yi, of));
          return;
        end
        ex = (xi < 0) ? -xi : xi;          // RTL negates x and y when x < 0
        ey = 0;
        ez = zi + (y0 / x0) * QZL;
        // tiny divisors run out of bits as x >> i goes to 0
        chk_z = fabs(x0) >= 0.25;
      end
    endcase

    ok_x = lane_ok(xo, ex, must, maybe);
    ok_y = lane_ok(yo, ey, must, maybe);
    if (!chk_z)       begin ok_z = 1; maybe = 1; end      // z not checked: ovf could go either way
    else if (z_angle) ok_z = fabs(wrap(zo - ez)) <= TOL;   // angles wrap, never saturate
    else              ok_z = lane_ok(zo, ez, must, maybe);

    info = $sformatf("%s in(x=%0d y=%0d z=%0d) got(x=%0d y=%0d z=%0d ovf=%0d) exp(x=%0.1f y=%0.1f z=%0.1f)",
                     mname, xi, yi, zi, xo, yo, zo, of, clamp(ex), clamp(ey),
                     z_angle ? ez : clamp(ez));
    note(ok_x && ok_y && ok_z, {"values  ", info});
    if (must)        note(of == 1, {"expected ovf=1  ", info});
    else if (!maybe) note(of == 0, {"expected ovf=0  ", info});
  endfunction

  // ---------------------------------------------------------------- watch the bus
  bit busy = 0;                       // an operation is in flight
  bit p_cl, p_rv;                     // its inputs
  int p_x, p_y, p_z;

  always @(posedge vif.clk) begin
    if (vif.rst) begin
      busy = 0;
    end else begin
      // a result comes out: check it against the op we saw go in
      if (vif.out_valid) begin
        if (!busy)
          note(0, "out_valid with no operation in flight");
        else begin
          n_ops++;
          check(p_cl, p_rv, p_x, p_y, p_z, vif.x_corr, vif.y_corr, vif.z, vif.ovf);
        end
        busy = 0;
      end
      // a start is taken (can be the same clock as out_valid: back to back)
      if (vif.start && vif.ready) begin
        busy = 1;
        p_cl = vif.mode_cl;  p_rv = vif.mode_rv;
        p_x  = vif.x_in;     p_y  = vif.y_in;    p_z = vif.z_in;
      end
    end
  end

endmodule
