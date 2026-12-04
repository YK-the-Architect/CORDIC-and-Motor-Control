// tb_pipe.sv : testbench for the pipelined CORDIC engine (cordic_pipe).
//
//   tb (drives) --> cordic_pipe_if --> cordic_pipe (DUT)
//                         |
//                         +-----------> cordic_pipe_ref_model (watches, predicts, checks)
//
// The tests only drive inputs (and out_ready); every result is checked by the model:
// values, ovf, the tag (order, nothing dropped or repeated) and that a stalled result holds.
//
//   P1  Reset             : in_ready = 1, out_valid = 0 after reset
//   P2  Latency           : one op comes out after exactly LAT clocks
//   P3  Rotation          : key angles and the +-90 / 180 deg fold edges, streamed
//   P4  Vectoring         : axes, quadrants, zero vector, z_in offset, streamed
//   P5  Multiply / divide : signs, z = 0, |y| >= |x| and x = 0 -> ovf, streamed
//   P6  Limits            : -2.0 / +1.99 / 0 inputs in every mode, saturation -> ovf
//   P7  Throughput        : one op per clock in, one result per clock out
//   P8  Bubbles           : random gaps between operations
//   P9  Stalls            : out_ready low at random, then a long stall (pipe fills, in_ready drops)
//   P10 Reset in flight   : ops in the pipe are dropped, nothing stray comes out, still works
//   P11 Random catch-all  : random modes, inputs, gaps and stalls
//
// Plusargs: +seed=<n>  +nrand=<n>  +verbose

module tb_pipe;

  localparam int W     = 16;        // data width
  localparam int N     = 16;        // iterations
  localparam int TAG_W = 4;
  localparam int LAT   = N + 5;     // default CUTS = all 1s: (N + 4) ranks + output register

  localparam bit CIRC = 0, LIN = 1; // mode_cl
  localparam bit ROT  = 0, VEC = 1; // mode_rv

  localparam real QXY  = real'(1 << (W - 2));
  localparam real QZL  = real'(1 << (W - 1));
  localparam int  WMAX = (1 << (W - 1)) - 1;
  localparam int  WMIN = -(1 << (W - 1));

  // ---------------------------------------------------------------- clock, interface, DUT, model
  logic clk = 0;
  always #5 clk = ~clk;

  cordic_pipe_if #(.W(W), .TAG_W(TAG_W)) vif (clk);

  cordic_pipe #(.WIDTH(W), .ITER(N), .TAG_W(TAG_W)) dut (
    .clk      (clk),
    .rst      (vif.rst),
    .in_valid (vif.in_valid),
    .in_ready (vif.in_ready),
    .mode_cl  (vif.mode_cl),
    .mode_rv  (vif.mode_rv),
    .x_in     (vif.x_in),
    .y_in     (vif.y_in),
    .z_in     (vif.z_in),
    .in_tag   (vif.in_tag),
    .out_valid(vif.out_valid),
    .out_ready(vif.out_ready),
    .x_corr   (vif.x_corr),
    .y_corr   (vif.y_corr),
    .z        (vif.z),
    .ovf      (vif.ovf),
    .out_tag  (vif.out_tag)
  );

  cordic_pipe_ref_model #(.W(W), .TAG_W(TAG_W)) u_ref (.vif(vif));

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

  // ---------------------------------------------------------------- out_ready (the consumer)
  // Every falling edge, out_ready is low with probability stall_pct %.
  // force_stall = 1 holds it low no matter what.
  int stall_pct   = 0;
  bit force_stall = 0;

  always @(negedge clk)
    vif.out_ready <= !force_stall && ($urandom_range(99, 0) >= stall_pct);

  // ---------------------------------------------------------------- driver tasks
  // All tasks start and end on a falling edge, so inputs never change near a rising edge.

  int tag = 0;                       // goes up by one for every op sent
  int cyc = 0;                       // clock counter
  always @(posedge clk) cyc++;

  task automatic reset_dut();
    vif.rst = 1; vif.in_valid = 0; vif.mode_cl = 0; vif.mode_rv = 0;
    vif.x_in = 0; vif.y_in = 0; vif.z_in = 0; vif.in_tag = 0;
    repeat (3) @(negedge clk);
    vif.rst = 0;
  endtask

  // Put one operation on the inputs and hold in_valid until the DUT takes it.
  // Calling send() again right away streams one op per clock.
  task automatic send(bit cl, bit rv, int x, int y, int z);
    vif.mode_cl = cl; vif.mode_rv = rv;
    vif.x_in = x; vif.y_in = y; vif.z_in = z;
    vif.in_tag = tag[TAG_W-1:0];
    vif.in_valid = 1;
    while (!vif.in_ready) @(negedge clk);   // taken on the next rising edge
    @(negedge clk);
    vif.in_valid = 0;
    tag++;
  endtask

  // Wait until every op sent has come out (with a timeout).
  task automatic wait_done();
    int t = 0;
    while (u_ref.q.size() != 0 && t < 5000) begin @(negedge clk); t++; end
    u_ref.note(u_ref.q.size() == 0, $sformatf("timeout: %0d ops never came out", u_ref.q.size()));
  endtask

  // random op in any mode; divides are legal (|y| < |x|) 3 out of 4 times
  task automatic send_random();
    int cl, rv, x, y, z, t;
    cl = $urandom_range(1, 0);
    rv = $urandom_range(1, 0);
    x = rand_code(); y = rand_code(); z = rand_code();
    if (cl && rv && $urandom_range(3, 0) != 0) begin
      if ((y < 0 ? -y : y) > (x < 0 ? -x : x)) begin t = x; x = y; y = t; end
      if ((y < 0 ? -y : y) == (x < 0 ? -x : x)) y = y / 2;
    end
    send(cl, rv, x, y, z);
  endtask

  // ---------------------------------------------------------------- tests
  task automatic p1_reset();
    u_ref.begin_test("P1  reset");
    reset_dut();
    u_ref.note(vif.in_ready === 1'b1,  "in_ready = 1 after reset");
    u_ref.note(vif.out_valid === 1'b0, "out_valid = 0 after reset");
    u_ref.end_test();
  endtask

  task automatic p2_latency();
    int lat;
    u_ref.begin_test($sformatf("P2  latency = %0d clocks", LAT));
    send(CIRC, ROT, xy(1.0), xy(0.0), deg(30));
    lat = 1;                                   // send() returns one clock after the op is taken
    while (!vif.out_valid && lat < 4 * LAT) begin @(negedge clk); lat++; end
    u_ref.note(lat == LAT, $sformatf("latency: expected %0d, got %0d", LAT, lat));
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p3_rotation();
    real angles[] = '{0, 30, 45, 60, 90, 120, 135, 179, -30, -45, -90, -135, -179, 180};
    int  q = 1 << (W - 2);                     // 90 deg in angle codes
    int  edges[] = '{q - 1, q, q + 1, -q - 1, -q, -q + 1, WMAX, WMIN, WMIN + 1, 0, 1, -1};
    u_ref.begin_test("P3  rotation: key angles, fold edges");
    foreach (angles[k]) begin
      send(CIRC, ROT, xy(1.0),  xy(0.0),  deg(angles[k]));
      send(CIRC, ROT, xy(0.5),  xy(-0.5), deg(angles[k]));
      send(CIRC, ROT, xy(-1.2), xy(0.7),  deg(angles[k]));
    end
    foreach (edges[k]) begin
      send(CIRC, ROT, xy(1.0), xy(0.0), edges[k]);
      send(CIRC, ROT, xy(0.6), xy(0.8), edges[k]);
    end
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p4_vectoring();
    real vx[] = '{1.0, -1.0, 0.0,  0.0, 0.7, -0.7,  0.7, -0.7, 1.5, 0.3, -1.9};
    real vy[] = '{0.0,  0.0, 1.0, -1.0, 0.7,  0.7, -0.7, -0.7, 0.2, 1.1, -0.1};
    u_ref.begin_test("P4  vectoring");
    foreach (vx[k]) begin
      send(CIRC, VEC, xy(vx[k]), xy(vy[k]), 0);
      send(CIRC, VEC, xy(vx[k]), xy(vy[k]), deg(30));
    end
    send(CIRC, VEC, 0, 0, 0);                  // zero vector
    send(CIRC, VEC, 0, 0, deg(-75));           // zero vector keeps z_in
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p5_mul_div();
    real zs[] = '{0.0, 0.5, -0.5, 0.99, -0.99, -1.0, 0.125};
    real xs[] = '{0.3, -0.7, 1.2, -1.5};
    real ys[] = '{0.0, 0.25, -0.4};
    real dx[] = '{1.0, -1.0,  1.0, -1.5, 0.5, 1.9,  0.3, -0.25};
    real dy[] = '{0.5,  0.5, -0.5, -0.75, 0.1, -1.8, 0.29, 0.2};
    u_ref.begin_test("P5  multiply / divide");
    foreach (zs[a]) foreach (xs[b]) foreach (ys[c])
      send(LIN, ROT, xy(xs[b]), xy(ys[c]), zl(zs[a]));
    foreach (dx[k]) send(LIN, VEC, xy(dx[k]), xy(dy[k]), 0);
    send(LIN, VEC, xy(1.0), xy(0.25), zl(0.5));      // z_in adds to y / x
    send(LIN, VEC, xy(0.5), xy(0.5),  0);            // |y| = |x|   -> ovf
    send(LIN, VEC, xy(0.5), xy(-0.9), 0);            // |y| > |x|   -> ovf
    send(LIN, VEC, 0,       xy(0.3),  0);            // divide by 0 -> ovf
    send(LIN, VEC, 0,       0,        0);            // 0 / 0       -> ovf
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p6_limits();
    int lim[] = '{WMIN, WMIN + 1, WMAX, 0};
    u_ref.begin_test("P6  input limits / saturation");
    for (int m = 0; m < 4; m++)
      foreach (lim[a]) foreach (lim[b]) foreach (lim[c])
        send(m[1], m[0], lim[a], lim[b], lim[c]);
    send(CIRC, VEC, xy(1.9), xy(1.9), 0);            // |v| = 2.69 -> x saturates
    send(CIRC, ROT, xy(1.9), xy(1.9), deg(45));      // y = 2.69   -> saturates
    send(LIN,  ROT, xy(1.9), xy(1.0), zl(0.9));      // 1 + 1.71   -> saturates
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p7_throughput();
    int n = 200, t0, cycles, ops0;
    u_ref.begin_test("P7  throughput: one op per clock");
    ops0 = u_ref.n_ops;
    t0 = cyc;
    repeat (n) send_random();                  // every mode, back to back
    while (u_ref.q.size() != 0 && cyc - t0 < 10 * n) @(negedge clk);
    cycles = cyc - t0;
    // n ops in, the last one needs LAT clocks to come out
    u_ref.note(u_ref.n_ops - ops0 == n, $sformatf("%0d results out, expected %0d", u_ref.n_ops - ops0, n));
    u_ref.note(cycles <= n + LAT, $sformatf("%0d ops took %0d clocks, expected %0d", n, cycles, n + LAT));
    u_ref.end_test();
  endtask

  task automatic p8_bubbles();
    u_ref.begin_test("P8  bubbles (gaps between ops)");
    repeat (300) begin
      send_random();
      repeat ($urandom_range(3, 0)) @(negedge clk);   // 0 to 3 empty clocks
    end
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p9_stalls();
    bit saw_full = 0;
    u_ref.begin_test("P9  stalls (out_ready low)");
    // random stalls: out_ready low half the time
    stall_pct = 50;
    repeat (300) send_random();
    wait_done();
    stall_pct = 0;
    // long stall: keep sending, the pipe fills and in_ready must drop
    force_stall = 1;
    fork
      repeat (LAT + 10) send_random();         // more than the pipe holds
      begin
        repeat (3 * LAT) begin
          if (!vif.in_ready) saw_full = 1;
          @(negedge clk);
        end
        force_stall = 0;                       // let it drain
      end
    join
    wait_done();
    u_ref.note(saw_full, "in_ready dropped while the output was stalled");
    u_ref.end_test();
  endtask

  task automatic p10_reset_in_flight();
    u_ref.begin_test("P10 reset with ops in flight");
    repeat (8) send_random();                  // 8 ops in the pipe
    reset_dut();
    u_ref.note(vif.in_ready === 1'b1, "in_ready = 1 after reset");
    repeat (2 * LAT) begin                     // the dropped ops must never come out
      u_ref.note(vif.out_valid === 1'b0, "no out_valid after reset");
      @(negedge clk);
    end
    send(CIRC, ROT, xy(1.0), xy(0.0), deg(45));   // and the engine still works
    send(LIN,  VEC, xy(1.0), xy(0.5), 0);
    wait_done();
    u_ref.end_test();
  endtask

  task automatic p11_random(int n);
    u_ref.begin_test($sformatf("P11 random catch-all (%0d ops)", n));
    stall_pct = 30;
    repeat (n) begin
      send_random();
      if ($urandom_range(3, 0) == 0) repeat ($urandom_range(4, 1)) @(negedge clk);   // some gaps
    end
    wait_done();
    stall_pct = 0;
    u_ref.end_test();
  endtask

  // ---------------------------------------------------------------- main
  initial begin
    int unsigned seed = 1;
    int nrand = 3000;
    void'($value$plusargs("seed=%d", seed));
    void'($value$plusargs("nrand=%d", nrand));
    if ($test$plusargs("verbose")) u_ref.verbose = 1;
    void'($urandom(seed));
    $display("tb_pipe: cordic_pipe W=%0d N=%0d LAT=%0d seed=%0d", W, N, LAT, seed);

    @(negedge clk);
    p1_reset();
    p2_latency();
    p3_rotation();
    p4_vectoring();
    p5_mul_div();
    p6_limits();
    p7_throughput();
    p8_bubbles();
    p9_stalls();
    p10_reset_in_flight();
    p11_random(nrand);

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
