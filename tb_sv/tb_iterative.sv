// tb_iterative.sv : testbench for the iterative CORDIC engine (cordic_ss).
//
//   tb (drives) --> cordic_if --> cordic_ss (DUT)
//                       |
//                       +-------> cordic_ref_model (watches, predicts, checks)
//
// The tests only drive inputs; every result is checked by the reference model.
//
//   T1  Reset            : ready = 1, out_valid = 0 after reset
//   T2  Rotation         : key angles 0, +-45, +-90, +-135, 180 ...
//   T3  Fold edges       : +-1 LSB around +-90 and 180 deg (the 180 deg pre-rotation)
//   T4  Vectoring        : axes, all four quadrants, zero vector, z_in offset
//   T5  Multiply         : z = 0, +-0.5, +-0.99, -1.0, every sign
//   T6  Divide           : signs, negative divisor, |y| >= |x| and x = 0 -> ovf
//   T7  Limits           : -2.0 / +1.99 inputs in every mode, saturation -> ovf
//   T8  Back to back     : a new start in the out_valid clock
//   T9  Start while busy : ignored while ready = 0
//   T10 Reset mid-run    : no stray out_valid, next op is fine
//   T11 Random catch-all : random modes and inputs over the full range
//
// Plusargs: +seed=<n>  +nrand=<n>  +verbose

module tb_iterative;

  localparam int W = 16;            // data width
  localparam int N = 16;            // iterations

  localparam bit CIRC = 0, LIN = 1; // mode_cl
  localparam bit ROT  = 0, VEC = 1; // mode_rv

  localparam real QXY  = real'(1 << (W - 2));
  localparam real QZL  = real'(1 << (W - 1));
  localparam int  WMAX = (1 << (W - 1)) - 1;
  localparam int  WMIN = -(1 << (W - 1));

  // ---------------------------------------------------------------- clock, interface, DUT, model
  logic clk = 0;
  always #5 clk = ~clk;

  cordic_if #(.W(W), .N(N)) vif (clk);

  cordic_ss #(.WIDTH(W), .ITER(N)) dut (
    .clk      (clk),
    .rst      (vif.rst),
    .x_in     (vif.x_in),
    .y_in     (vif.y_in),
    .z_in     (vif.z_in),
    .start    (vif.start),
    .mode_cl  (vif.mode_cl),
    .mode_rv  (vif.mode_rv),
    .out_valid(vif.out_valid),
    .ready    (vif.ready),
    .x_corr   (vif.x_corr),
    .y_corr   (vif.y_corr),
    .z        (vif.z),
    .ovf      (vif.ovf)
  );

  cordic_ref_model #(.W(W)) u_ref (.vif(vif));

  // ---------------------------------------------------------------- number helpers
  function automatic int sat(int c);
    return c > WMAX ? WMAX : c < WMIN ? WMIN : c;
  endfunction

  function automatic int rnd(real v);       // round to nearest
    return $rtoi(v + (v >= 0 ? 0.5 : -0.5));
  endfunction

  function automatic int xy(real v);   return sat(rnd(v * QXY)); endfunction   // Q2.(W-2) code
  function automatic int zl(real v);   return sat(rnd(v * QZL)); endfunction   // Q1.(W-1) code
  function automatic int deg(real d);                                          // angle code, wrapped
    int c = rnd(d / 360.0 * real'(1 << W)) & ((1 << W) - 1);
    return c > WMAX ? c - (1 << W) : c;
  endfunction

  function automatic int rand_code();       // any W-bit signed code
    return int'($urandom_range((1 << W) - 1, 0)) + WMIN;
  endfunction

  // ---------------------------------------------------------------- driver tasks
  // All tasks start and end on a falling edge, so inputs never change near a rising edge.

  task automatic reset_dut();
    vif.rst = 1; vif.start = 0; vif.mode_cl = 0; vif.mode_rv = 0;
    vif.x_in = 0; vif.y_in = 0; vif.z_in = 0;
    repeat (3) @(negedge clk);
    vif.rst = 0;
  endtask

  // Put an operation on the inputs and hold start until the DUT takes it (start && ready).
  // Returns right after it is taken, so calling send() again gives a back-to-back start.
  task automatic send(bit cl, bit rv, int x, int y, int z);
    vif.mode_cl = cl; vif.mode_rv = rv;
    vif.x_in = x; vif.y_in = y; vif.z_in = z;
    vif.start = 1;
    while (!vif.ready) @(negedge clk);   // taken on the next rising edge
    @(negedge clk);
    vif.start = 0;
  endtask

  // Wait until the model has seen the result of everything sent (with a timeout).
  task automatic wait_done();
    int t = 0;
    while (u_ref.busy && t < 4 * N + 20) begin @(negedge clk); t++; end
    u_ref.note(!u_ref.busy, "timeout: no out_valid");
  endtask

  // one operation, start to finish
  task automatic run(bit cl, bit rv, int x, int y, int z);
    send(cl, rv, x, y, z);
    wait_done();
  endtask

  // ---------------------------------------------------------------- tests
  task automatic t1_reset();
    u_ref.begin_test("T1  reset");
    reset_dut();
    u_ref.note(vif.ready === 1'b1,     "ready = 1 after reset");
    u_ref.note(vif.out_valid === 1'b0, "out_valid = 0 after reset");
    u_ref.end_test();
  endtask

  task automatic t2_rotation();
    real angles[] = '{0, 30, 45, 60, 90, 120, 135, 179, -30, -45, -90, -135, -179, 180};
    u_ref.begin_test("T2  rotation key angles");
    foreach (angles[k]) begin
      run(CIRC, ROT, xy(1.0),  xy(0.0),  deg(angles[k]));
      run(CIRC, ROT, xy(0.5),  xy(-0.5), deg(angles[k]));
      run(CIRC, ROT, xy(-1.2), xy(0.7),  deg(angles[k]));
    end
    u_ref.end_test();
  endtask

  task automatic t3_fold_edges();
    int q = 1 << (W - 2);                   // 90 deg in angle codes
    int edges[] = '{q - 1, q, q + 1, -q - 1, -q, -q + 1, WMAX, WMIN, WMIN + 1, 0, 1, -1};
    u_ref.begin_test("T3  rotation fold edges");
    foreach (edges[k]) begin
      run(CIRC, ROT, xy(1.0), xy(0.0), edges[k]);
      run(CIRC, ROT, xy(0.6), xy(0.8), edges[k]);
    end
    u_ref.end_test();
  endtask

  task automatic t4_vectoring();
    real vx[] = '{1.0, -1.0, 0.0,  0.0, 0.7, -0.7,  0.7, -0.7, 1.5, 0.3, -1.9};
    real vy[] = '{0.0,  0.0, 1.0, -1.0, 0.7,  0.7, -0.7, -0.7, 0.2, 1.1, -0.1};
    u_ref.begin_test("T4  vectoring");
    foreach (vx[k]) begin
      run(CIRC, VEC, xy(vx[k]), xy(vy[k]), 0);
      run(CIRC, VEC, xy(vx[k]), xy(vy[k]), deg(30));   // z_in adds to the angle
    end
    run(CIRC, VEC, 0, 0, 0);                            // zero vector
    run(CIRC, VEC, 0, 0, deg(-75));                     // zero vector keeps z_in
    u_ref.end_test();
  endtask

  task automatic t5_multiply();
    real zs[] = '{0.0, 0.5, -0.5, 0.99, -0.99, -1.0, 0.125};
    real xs[] = '{0.3, -0.7, 1.2, -1.5};
    real ys[] = '{0.0, 0.25, -0.4};
    u_ref.begin_test("T5  multiply (linear rotation)");
    foreach (zs[a]) foreach (xs[b]) foreach (ys[c])
      run(LIN, ROT, xy(xs[b]), xy(ys[c]), zl(zs[a]));
    u_ref.end_test();
  endtask

  task automatic t6_divide();
    real dx[] = '{1.0, -1.0,  1.0, -1.5, 0.5, 1.9,  0.3, -0.25};
    real dy[] = '{0.5,  0.5, -0.5, -0.75, 0.1, -1.8, 0.29, 0.2};
    u_ref.begin_test("T6  divide (linear vectoring)");
    foreach (dx[k]) run(LIN, VEC, xy(dx[k]), xy(dy[k]), 0);
    run(LIN, VEC, xy(1.0), xy(0.25), zl(0.5));          // z_in adds to y / x
    // out of range: model expects ovf = 1
    run(LIN, VEC, xy(0.5),  xy(0.5),  0);               // |y| = |x|
    run(LIN, VEC, xy(0.5),  xy(-0.9), 0);               // |y| > |x|
    run(LIN, VEC, 0,        xy(0.3),  0);               // divide by zero
    run(LIN, VEC, 0,        0,        0);               // 0 / 0
    u_ref.end_test();
  endtask

  task automatic t7_limits();
    int lim[] = '{WMIN, WMIN + 1, WMAX, 0};
    u_ref.begin_test("T7  input limits / saturation");
    for (int m = 0; m < 4; m++)
      foreach (lim[a]) foreach (lim[b]) foreach (lim[c])
        run(m[1], m[0], lim[a], lim[b], lim[c]);
    run(CIRC, VEC, xy(1.9), xy(1.9), 0);                // |v| = 2.69 -> x saturates
    run(CIRC, ROT, xy(1.9), xy(1.9), deg(45));          // y = 2.69 -> saturates
    run(LIN,  ROT, xy(1.9), xy(1.0), zl(0.9));          // 1 + 1.71 -> saturates
    u_ref.end_test();
  endtask

  task automatic t8_back_to_back();
    int ops0 = u_ref.n_ops;
    u_ref.begin_test("T8  back to back starts");
    send(CIRC, ROT, xy(1.0), xy(0.0), deg(60));
    send(CIRC, VEC, xy(0.5), xy(0.5), 0);
    send(LIN,  ROT, xy(0.8), xy(0.1), zl(-0.4));
    send(LIN,  VEC, xy(1.2), xy(0.6), 0);
    send(CIRC, ROT, xy(-0.3), xy(0.9), deg(-120));
    wait_done();
    u_ref.note(u_ref.n_ops - ops0 == 5, $sformatf("5 results out, got %0d", u_ref.n_ops - ops0));
    u_ref.end_test();
  endtask

  task automatic t9_start_while_busy();
    int ops0 = u_ref.n_ops;
    u_ref.begin_test("T9  start while busy is ignored");
    send(CIRC, ROT, xy(1.0), xy(0.0), deg(30));
    repeat (3) @(negedge clk);
    // try to start something else while ready = 0
    vif.mode_cl = LIN; vif.mode_rv = ROT;
    vif.x_in = xy(1.5); vif.y_in = xy(1.5); vif.z_in = zl(0.9);
    repeat (5) begin
      u_ref.note(vif.ready === 1'b0, "ready = 0 while running");
      vif.start = 1;
      @(negedge clk);
    end
    vif.start = 0;
    wait_done();
    repeat (2 * N) @(negedge clk);     // the model flags any extra out_valid
    u_ref.note(u_ref.n_ops - ops0 == 1, $sformatf("1 result out, got %0d", u_ref.n_ops - ops0));
    u_ref.end_test();
  endtask

  task automatic t10_reset_mid_run();
    u_ref.begin_test("T10 reset in the middle of an op");
    send(CIRC, ROT, xy(1.0), xy(0.0), deg(45));
    repeat (5) @(negedge clk);
    reset_dut();
    u_ref.note(vif.ready === 1'b1, "ready = 1 after reset");
    repeat (2 * N) begin                 // the aborted op must never come out
      u_ref.note(vif.out_valid === 1'b0, "no out_valid after reset");
      @(negedge clk);
    end
    run(CIRC, ROT, xy(1.0), xy(0.0), deg(45));          // and the engine still works
    u_ref.end_test();
  endtask

  task automatic t11_random(int n);
    int cl, rv, x, y, z, tmp;
    u_ref.begin_test($sformatf("T11 random catch-all (%0d ops)", n));
    repeat (n) begin
      cl = $urandom_range(1, 0);
      rv = $urandom_range(1, 0);
      x = rand_code(); y = rand_code(); z = rand_code();
      // divide: 3 out of 4 times make it a legal divide (|y| < |x|)
      if (cl && rv && $urandom_range(3, 0) != 0) begin
        if ((y < 0 ? -y : y) > (x < 0 ? -x : x)) begin tmp = x; x = y; y = tmp; end
        if ((y < 0 ? -y : y) == (x < 0 ? -x : x)) y = y / 2;
      end
      // half the time leave the next start right behind this one
      if ($urandom_range(1, 0)) run(cl, rv, x, y, z);
      else                      send(cl, rv, x, y, z);
    end
    wait_done();
    u_ref.end_test();
  endtask

  // ---------------------------------------------------------------- main
  initial begin
    int unsigned seed = 1;
    int nrand = 2000;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("nrand=%d", nrand));
    if ($test$plusargs("verbose")) u_ref.verbose = 1;
    void'($urandom(seed));
    $display("tb_iterative: cordic_ss W=%0d N=%0d seed=%0d", W, N, seed);

    @(negedge clk);
    t1_reset();
    t2_rotation();
    t3_fold_edges();
    t4_vectoring();
    t5_multiply();
    t6_divide();
    t7_limits();
    t8_back_to_back();
    t9_start_while_busy();
    t10_reset_mid_run();
    t11_random(nrand);

    u_ref.report();
    $finish;
  end

  // safety net in case something hangs
  initial begin
    #50ms;
    $display("*** GLOBAL TIMEOUT ***");
    $finish;
  end

endmodule
