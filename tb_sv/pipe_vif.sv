// pipe_vif.sv : the signals of cordic_pipe in one bundle.
// Like cordic_if (iterative engine), plus the valid/ready handshake on both
// sides and a tag that travels with each operation.

interface cordic_pipe_if #(parameter int W = 16, parameter int TAG_W = 4) (input logic clk);

  // inputs to the DUT
  logic                rst;
  logic                in_valid;   // an operation is on the inputs
  logic                out_ready;  // the consumer takes a result this clock
  logic                mode_cl;    // 0 = circular, 1 = linear
  logic                mode_rv;    // 0 = rotation, 1 = vectoring
  logic signed [W-1:0] x_in, y_in, z_in;
  logic [TAG_W-1:0]    in_tag;

  // outputs from the DUT
  logic                in_ready;   // the DUT takes an operation this clock
  logic                out_valid;  // a result is on the outputs
  logic                ovf;
  logic signed [W-1:0] x_corr, y_corr, z;
  logic [TAG_W-1:0]    out_tag;

  // testbench side: drives inputs, reads outputs
  modport tb  (input  clk, in_ready, out_valid, ovf, x_corr, y_corr, z, out_tag,
               output rst, in_valid, out_ready, mode_cl, mode_rv, x_in, y_in, z_in, in_tag);

  // reference model side: only watches
  modport mon (input clk, rst, in_valid, out_ready, mode_cl, mode_rv, x_in, y_in, z_in, in_tag,
                     in_ready, out_valid, ovf, x_corr, y_corr, z, out_tag);

  // ---------------------------------------------------------------- assertions
  // Protocol rules, checked every clock (the reference model checks values and order).

  // B1: a result never has X/Z bits
  b_no_x:    assert property (@(posedge clk) disable iff (rst)
                              out_valid |-> !$isunknown({x_corr, y_corr, z, ovf, out_tag}))
               else $error("B1: X on outputs with out_valid");
  // B2: a stalled result holds still until it is taken
  b_hold:    assert property (@(posedge clk) disable iff (rst)
                              out_valid && !out_ready |=>
                              out_valid && $stable({x_corr, y_corr, z, ovf, out_tag}))
               else $error("B2: stalled result changed or vanished");
  // B3: the driver holds an op steady until it is taken (checks the testbench side)
  b_in_hold: assert property (@(posedge clk) disable iff (rst)
                              in_valid && !in_ready |=>
                              in_valid && $stable({mode_cl, mode_rv, x_in, y_in, z_in, in_tag}))
               else $error("B3: op changed before it was taken");
  // B4: out_valid is low right after reset
  b_rst:     assert property (@(posedge clk) $fell(rst) |-> !out_valid)
               else $error("B4: out_valid high right after reset");

endinterface
