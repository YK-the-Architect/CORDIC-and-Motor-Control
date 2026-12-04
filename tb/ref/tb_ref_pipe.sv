`timescale 1ns/1ps
// tb/ref/tb_ref_pipe.sv : the pipelined engine (cordic_pipe) against the reference model.
// Same vectors, same reference and same checks as tb_ref_ss.sv; only the handshake differs.
//   +NV=<n>     number of vectors (default 5000)
//   +STALL=<p>  percent of clocks the consumer is not ready (default 25), so the stall path is used
// A new operation is offered every clock. Results must come out once each, in order (checked
// with the tag), and every result (x_corr, y_corr, z, ovf) must equal cordic_ref() exactly.
module tb_ref_pipe;
  import cordic_ref_pkg::*;

  parameter logic [N + 3 : 0] CUTS = '1;      // register ranks (default: all 20)

  logic clk = 0, rst = 1;
  always #5 clk = ~clk;

  logic in_valid = 0, in_ready, mode_cl = 0, mode_rv = 0, out_valid, out_ready = 1, ovf;
  logic signed [W-1:0] x_in = 0, y_in = 0, z_in = 0, x_corr, y_corr, z;
  logic [3:0] in_tag = 0, out_tag;

  cordic_pipe #(.WIDTH(W), .ITER(N), .CUTS(CUTS)) dut (.clk, .rst, .in_valid, .in_ready, .mode_cl,
      .mode_rv, .x_in, .y_in, .z_in, .in_tag, .out_valid, .out_ready, .x_corr, .y_corr, .z, .ovf,
      .out_tag);

  int nv = 5000, stall = 25, n_pass = 0, n_fail = 0, n_out = 0, n_stall = 0, cyc = 0;
  int n_mode [4];
  int sent = 0;

  // producer: offer vector 'sent' every clock until it is taken
  always @(negedge clk) if (!rst) begin
    bit cl, rv;
    int x, y, zz;
    if (sent < nv) begin
      get_vector(sent, cl, rv, x, y, zz);
      in_valid <= 1;
      mode_cl <= cl; mode_rv <= rv;
      x_in <= W'(x); y_in <= W'(y); z_in <= W'(zz);
      in_tag <= 4'(sent);
    end else in_valid <= 0;
    // consumer: not ready on about STALL percent of clocks
    out_ready <= (mix(32'(cyc) + 32'h5eed) % 100) >= 32'(stall);
    cyc++;
  end
  always @(posedge clk) if (!rst && in_valid && in_ready) sent <= sent + 1;

  // checker: result n_out must be vector n_out
  always @(posedge clk) if (!rst) begin
    if (out_valid && !out_ready) n_stall++;
    if (out_valid && out_ready) begin
      bit cl, rv, e_ovf;
      int x, y, zz, ex, ey, ez;
      get_vector(n_out, cl, rv, x, y, zz);
      cordic_ref(cl, rv, x, y, zz, ex, ey, ez, e_ovf);
      n_mode[{cl, rv}]++;
      if (out_tag === 4'(n_out) && x_corr === W'(ex) && y_corr === W'(ey) && z === W'(ez) && ovf === e_ovf)
        n_pass++;
      else begin
        n_fail++;
        if (n_fail <= 10)
          $display("FAIL #%0d %s in (%0d, %0d, %0d): got (%0d, %0d, %0d, ovf %0d, tag %0d) want (%0d, %0d, %0d, ovf %0d, tag %0d)",
                   n_out, mode_name(cl, rv), x, y, zz, x_corr, y_corr, z, ovf, out_tag, ex, ey, ez, e_ovf, n_out % 16);
      end
      n_out++;
    end
  end

  initial begin
    void'($value$plusargs("NV=%d", nv));
    void'($value$plusargs("STALL=%d", stall));
    repeat (3) @(negedge clk);
    rst = 0;
    wait (n_out == nv);
    repeat (5) @(posedge clk);
    $display("tb_ref_pipe: %0d vectors (rotation %0d, vectoring %0d, multiply %0d, divide %0d), %0d stalled clocks",
             nv, n_mode[0], n_mode[1], n_mode[2], n_mode[3], n_stall);
    $display("tb_ref_pipe: %0d checks passed, %0d failed", n_pass, n_fail);
    $display("%s", (n_fail == 0 && n_out == nv && !out_valid) ? "PASS" : "FAIL");
    $finish;
  end

  initial begin
    #50_000_000;
    $display("FAIL: timeout, %0d of %0d results", n_out, nv);
    $finish;
  end
endmodule
