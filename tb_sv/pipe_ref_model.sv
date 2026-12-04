// pipe_ref_model.sv : reference model + checker for cordic_pipe (pipelined engine).
//
// The math is the same as iterative_ref_model.sv (cordic_pipe gives the same results as
// cordic_ss): check() below is a straight copy. What is different is how the bus is watched:
//   - many operations are in flight at once, so they wait in a queue (first in, first out)
//   - an operation goes in on   in_valid  && in_ready
//   - a result comes out on     out_valid && out_ready
//   - each result must carry the tag of the operation it belongs to (catches drops,
//     repeats and reordering)
//   - while out_valid && !out_ready (a stall), the result and its tag must hold still
//
// Number formats and modes: see iterative_ref_model.sv.

module cordic_pipe_ref_model #(
  parameter int  W     = 16,
  parameter int  TAG_W = 4,
  parameter real TOL   = 2.0          // allowed error in LSBs
) (
  cordic_pipe_if.mon vif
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
  typedef struct {
    bit cl, rv;
    int x, y, z;
    int tag;
  } op_t;

  op_t q[$];                          // operations in flight, oldest first
  op_t o;                             // one op going in or coming out

  // what was on the outputs during a stall, to check it holds
  bit held = 0;
  int h_x, h_y, h_z, h_tag;
  bit h_ovf;

  always @(posedge vif.clk) begin
    if (vif.rst) begin
      q.delete();                     // reset drops everything in flight
      held = 0;
    end else begin
      // last clock was a stall: the same result must still be there
      if (held)
        note(vif.out_valid && vif.x_corr == h_x && vif.y_corr == h_y && vif.z == h_z &&
             vif.ovf == h_ovf && vif.out_tag == h_tag,
             $sformatf("stalled result changed: was x=%0d y=%0d z=%0d tag=%0d, now valid=%0d x=%0d y=%0d z=%0d tag=%0d",
                       h_x, h_y, h_z, h_tag, vif.out_valid, vif.x_corr, vif.y_corr, vif.z, vif.out_tag));

      held = vif.out_valid && !vif.out_ready;
      h_x = vif.x_corr; h_y = vif.y_corr; h_z = vif.z; h_ovf = vif.ovf; h_tag = vif.out_tag;

      // a result is taken: it must be the oldest operation in flight
      if (vif.out_valid && vif.out_ready) begin
        if (q.size() == 0)
          note(0, "result came out with no operation in flight");
        else begin
          o = q.pop_front();
          n_ops++;
          note(vif.out_tag == o.tag,
               $sformatf("tag: expected %0d, got %0d (dropped / repeated / out of order)", o.tag, vif.out_tag));
          check(o.cl, o.rv, o.x, o.y, o.z, vif.x_corr, vif.y_corr, vif.z, vif.ovf);
        end
      end

      // an operation is taken
      if (vif.in_valid && vif.in_ready) begin
        o.cl = vif.mode_cl;  o.rv = vif.mode_rv;
        o.x  = vif.x_in;     o.y  = vif.y_in;     o.z = vif.z_in;
        o.tag = vif.in_tag;
        q.push_back(o);
      end
    end
  end

endmodule
