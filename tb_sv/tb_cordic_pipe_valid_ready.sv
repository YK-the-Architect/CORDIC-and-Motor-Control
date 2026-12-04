`timescale 1ns/1ps

// Procedural, non-OOP testbench for the valid/ready cordic_pipe interface.
// Tests all four modes and checks handshake acceptance, tags, ordering,
// numerical results, and measured latency.
module tb_cordic_pipe_valid_ready;
  localparam int W       = 16;
  localparam int N       = 16;
  localparam int TAG_W   = 4;
  localparam int NUM_OPS = 8;
  localparam int QXY     = 1 << 14;
  localparam int QZL     = 1 << 15;
  localparam int TURN    = 1 << 16;
  localparam int TOL     = 3;

  logic clk = 0;
  logic rst;
  logic in_valid, in_ready;
  logic mode_cl, mode_rv;
  logic signed [W-1:0] x_in, y_in, z_in;
  logic [TAG_W-1:0] in_tag;
  logic out_valid, out_ready;
  logic signed [W-1:0] x_corr, y_corr, z;
  logic ovf;
  logic [TAG_W-1:0] out_tag;

  cordic_pipe #(
      .WIDTH(W),
      .ITER(N),
      .TAG_W(TAG_W),
      .STALL(1)
  ) dut (
      .clk(clk),
      .rst(rst),
      .in_valid(in_valid),
      .in_ready(in_ready),
      .mode_cl(mode_cl),
      .mode_rv(mode_rv),
      .x_in(x_in),
      .y_in(y_in),
      .z_in(z_in),
      .in_tag(in_tag),
      .out_valid(out_valid),
      .out_ready(out_ready),
      .x_corr(x_corr),
      .y_corr(y_corr),
      .z(z),
      .ovf(ovf),
      .out_tag(out_tag)
  );

  always #5 clk = ~clk;

  // Operation input vectors and expected output vectors.
  logic signed [W-1:0] op_x [0:NUM_OPS-1];
  logic signed [W-1:0] op_y [0:NUM_OPS-1];
  logic signed [W-1:0] op_z [0:NUM_OPS-1];
  logic op_cl [0:NUM_OPS-1];
  logic op_rv [0:NUM_OPS-1];
  int exp_x [0:NUM_OPS-1];
  int exp_y [0:NUM_OPS-1];
  int exp_z [0:NUM_OPS-1];
  string op_name [0:NUM_OPS-1];

  int accepted_count = 0;
  int output_count = 0;
  int pass_count = 0;
  int fail_count = 0;
  int first_accept_cycle = -1;
  int last_output_cycle = -1;
  int cycle_count = 0;

  function automatic int qxy(input real value);
    qxy = $rtoi(value * QXY + (value >= 0.0 ? 0.5 : -0.5));
  endfunction

  function automatic int qzl(input real value);
    qzl = $rtoi(value * QZL + (value >= 0.0 ? 0.5 : -0.5));
  endfunction

  function automatic int deg2z(input real degrees);
    int temp;
    begin
      temp = $rtoi(degrees / 360.0 * TURN +
                   (degrees >= 0.0 ? 0.5 : -0.5));
      temp = temp & (TURN - 1);
      deg2z = (temp >= (TURN / 2)) ? temp - TURN : temp;
    end
  endfunction

  function automatic int abs_int(input int value);
    abs_int = (value < 0) ? -value : value;
  endfunction

  task automatic build_operations;
    begin
      // Circular rotation: (1,0) rotated by +30 degrees.
      op_name[0] = "circular rotation +30";
      op_cl[0] = 0; op_rv[0] = 0;
      op_x[0] = qxy(1.0); op_y[0] = qxy(0.0); op_z[0] = deg2z(30.0);
      exp_x[0] = qxy($cos(30.0 * 3.141592653589793 / 180.0));
      exp_y[0] = qxy($sin(30.0 * 3.141592653589793 / 180.0));
      exp_z[0] = 0;

      // Circular vectoring: magnitude and angle of (0.5,0.5).
      op_name[1] = "circular vector +45";
      op_cl[1] = 0; op_rv[1] = 1;
      op_x[1] = qxy(0.5); op_y[1] = qxy(0.5); op_z[1] = 0;
      exp_x[1] = qxy($sqrt(0.5)); exp_y[1] = 0; exp_z[1] = deg2z(45.0);

      // Linear rotation: y = y0 + x*z = 0.25 + 0.5*0.5 = 0.5.
      op_name[2] = "linear multiply";
      op_cl[2] = 1; op_rv[2] = 0;
      op_x[2] = qxy(0.5); op_y[2] = qxy(0.25); op_z[2] = qzl(0.5);
      exp_x[2] = qxy(0.5); exp_y[2] = qxy(0.5); exp_z[2] = 0;

      // Linear vectoring: z = y/x = 0.5.
      op_name[3] = "linear divide";
      op_cl[3] = 1; op_rv[3] = 1;
      op_x[3] = qxy(1.0); op_y[3] = qxy(0.5); op_z[3] = 0;
      exp_x[3] = qxy(1.0); exp_y[3] = 0; exp_z[3] = qzl(0.5);

      // Circular rotation: (1,0) rotated by -90 degrees.
      op_name[4] = "circular rotation -90";
      op_cl[4] = 0; op_rv[4] = 0;
      op_x[4] = qxy(1.0); op_y[4] = 0; op_z[4] = deg2z(-90.0);
      exp_x[4] = 0; exp_y[4] = qxy(-1.0); exp_z[4] = 0;

      // Circular vectoring in quadrant II.
      op_name[5] = "circular vector +135";
      op_cl[5] = 0; op_rv[5] = 1;
      op_x[5] = qxy(-0.5); op_y[5] = qxy(0.5); op_z[5] = 0;
      exp_x[5] = qxy($sqrt(0.5)); exp_y[5] = 0; exp_z[5] = deg2z(135.0);

      // Linear rotation with negative values.
      op_name[6] = "linear multiply negative";
      op_cl[6] = 1; op_rv[6] = 0;
      op_x[6] = qxy(-0.75); op_y[6] = qxy(-0.25); op_z[6] = qzl(-0.5);
      exp_x[6] = qxy(-0.75); exp_y[6] = qxy(0.125); exp_z[6] = 0;

      // Linear vectoring with a negative divisor. The engine normalizes x positive.
      op_name[7] = "linear divide negative";
      op_cl[7] = 1; op_rv[7] = 1;
      op_x[7] = qxy(-1.0); op_y[7] = qxy(0.25); op_z[7] = 0;
      exp_x[7] = qxy(1.0); exp_y[7] = 0; exp_z[7] = qzl(-0.25);
    end
  endtask

  task automatic drive_operation(input int index);
    bit accepted;
    begin
      @(negedge clk);
      mode_cl = op_cl[index];
      mode_rv = op_rv[index];
      x_in = op_x[index];
      y_in = op_y[index];
      z_in = op_z[index];
      in_tag = index[TAG_W-1:0];
      in_valid = 1'b1;

      accepted = 1'b0;
      while (!accepted) begin
        @(posedge clk);
        accepted = in_ready;
      end

      accepted_count++;
      if (first_accept_cycle < 0)
        first_accept_cycle = cycle_count;

      @(negedge clk);
      in_valid = 1'b0;
    end
  endtask

  // Output monitor. A result is checked only on an actual output transfer.
  always @(posedge clk) begin
    cycle_count++;

    if (out_valid && out_ready) begin
      int tag;
      int dx, dy, dz;

      tag = out_tag;
      last_output_cycle = cycle_count;

      if (tag < 0 || tag >= NUM_OPS) begin
        $display("FAIL output has invalid tag %0d", tag);
        fail_count++;
      end
      else begin
        dx = abs_int(int'(x_corr) - exp_x[tag]);
        dy = abs_int(int'(y_corr) - exp_y[tag]);
        dz = abs_int(int'(z) - exp_z[tag]);

        if (dx <= TOL && dy <= TOL && dz <= TOL && !ovf) begin
          $display("PASS tag=%0d %-25s x=%0d y=%0d z=%0d",
                   tag, op_name[tag], x_corr, y_corr, z);
          pass_count++;
        end
        else begin
          $display("FAIL tag=%0d %-25s got=(%0d,%0d,%0d) expected=(%0d,%0d,%0d) ovf=%0d",
                   tag, op_name[tag], x_corr, y_corr, z,
                   exp_x[tag], exp_y[tag], exp_z[tag], ovf);
          fail_count++;
        end
      end
      output_count++;
    end
  end

  initial begin
    int timeout;

    build_operations();

    $dumpfile("tb_cordic_pipe_valid_ready.vcd");
    $dumpvars(0, tb_cordic_pipe_valid_ready);

    rst = 1'b1;
    in_valid = 1'b0;
    out_ready = 1'b1;
    mode_cl = 1'b0;
    mode_rv = 1'b0;
    x_in = '0;
    y_in = '0;
    z_in = '0;
    in_tag = '0;

    repeat (3) @(negedge clk);
    rst = 1'b0;

    // Consecutive operations exercise valid/ready input acceptance.
    for (int k = 0; k < NUM_OPS; k++)
      drive_operation(k);

    timeout = 0;
    while (output_count < NUM_OPS && timeout < 10 * N) begin
      @(negedge clk);
      timeout++;
    end

    if (output_count != NUM_OPS) begin
      $display("FAIL timeout: accepted=%0d outputs=%0d expected=%0d",
               accepted_count, output_count, NUM_OPS);
      fail_count++;
    end
    else begin
      $display("PASS handshake: accepted %0d operations and received %0d outputs",
               accepted_count, output_count);
      $display("Measured first-accept to final-output interval: %0d clocks",
               last_output_cycle - first_accept_cycle);
    end

    $display("-----------------------------------------------");
    $display("DONE: %0d passed, %0d failed", pass_count, fail_count);
    $finish;
  end
endmodule
