`timescale 1ns/1ps
// tb/ref/tb_ref_ss.sv : the iterative engine (cordic_ss) against the reference model.
// Same vectors, same reference and same checks as tb_ref_pipe.sv; only the handshake differs.
//   +NV=<n>   number of vectors (default 5000)
// Every result (x_corr, y_corr, z, ovf) must equal cordic_ref() exactly.
module tb_ref_ss;
  import cordic_ref_pkg::*;

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic start = 0, mode_cl = 0, mode_rv = 0, out_valid, ready, ovf;
  logic signed [W-1:0] x_in = 0, y_in = 0, z_in = 0, x_corr, y_corr, z;

  cordic_ss #(.WIDTH(W), .ITER(N)) dut (.clk, .rst, .x_in, .y_in, .z_in, .start, .mode_cl, .mode_rv,
      .out_valid, .ready, .x_corr, .y_corr, .z, .ovf);

  int nv = 5000, n_pass = 0, n_fail = 0;
  int n_mode [4];

  initial begin
    bit cl, rv, e_ovf;
    int x, y, zz, ex, ey, ez;
    void'($value$plusargs("NV=%d", nv));
    repeat (3) @(negedge clk);
    rst = 0;
    for (int k = 0; k < nv; k++) begin
      get_vector(k, cl, rv, x, y, zz);
      cordic_ref(cl, rv, x, y, zz, ex, ey, ez, e_ovf);
      // drive one operation: start is taken on the clock where start && ready
      while (!ready) @(negedge clk);
      mode_cl = cl; mode_rv = rv;
      x_in = W'(x); y_in = W'(y); z_in = W'(zz);
      start = 1;
      @(negedge clk);
      start = 0;
      while (!out_valid) @(negedge clk);
      n_mode[{cl, rv}]++;
      if (x_corr === W'(ex) && y_corr === W'(ey) && z === W'(ez) && ovf === e_ovf) n_pass++;
      else begin
        n_fail++;
        if (n_fail <= 10)
          $display("FAIL #%0d %s in (%0d, %0d, %0d): got (%0d, %0d, %0d, ovf %0d) want (%0d, %0d, %0d, ovf %0d)",
                   k, mode_name(cl, rv), x, y, zz, x_corr, y_corr, z, ovf, ex, ey, ez, e_ovf);
      end
    end
    $display("tb_ref_ss: %0d vectors (rotation %0d, vectoring %0d, multiply %0d, divide %0d)",
             nv, n_mode[0], n_mode[1], n_mode[2], n_mode[3]);
    $display("tb_ref_ss: %0d checks passed, %0d failed", n_pass, n_fail);
    $display("%s", n_fail == 0 ? "PASS" : "FAIL");
    $finish;
  end

  initial begin
    #50_000_000;
    $display("FAIL: timeout");
    $finish;
  end
endmodule
