// iterative_vif.sv : the signals of cordic_ss in one bundle.
// The testbench drives the inputs through it, and the reference model watches
// the same signals to work out what the DUT should produce.

interface cordic_if #(parameter int W = 16, parameter int N = 16) (input logic clk);

  // inputs to the DUT
  logic                rst;
  logic                start;
  logic                mode_cl;   // 0 = circular, 1 = linear
  logic                mode_rv;   // 0 = rotation, 1 = vectoring
  logic signed [W-1:0] x_in, y_in, z_in;

  // outputs from the DUT
  logic                out_valid;
  logic                ready;
  logic                ovf;
  logic signed [W-1:0] x_corr, y_corr, z;

  // testbench side: drives inputs, reads outputs
  modport tb  (input clk, out_valid, ready, ovf, x_corr, y_corr, z,
               output rst, start, mode_cl, mode_rv, x_in, y_in, z_in);

  // reference model side: only watches
  modport mon (input clk, rst, start, mode_cl, mode_rv, x_in, y_in, z_in,
                     out_valid, ready, ovf, x_corr, y_corr, z);

  // ---------------------------------------------------------------- assertions
  // Protocol / timing rules, checked every clock (the reference model checks values).

  // A1: a result never has X/Z bits
  a_no_x:    assert property (@(posedge clk) disable iff (rst)
                              out_valid |-> !$isunknown({x_corr, y_corr, z, ovf}))
               else $error("A1: X on outputs with out_valid");
  // A2: out_valid is a one-clock pulse
  a_pulse:   assert property (@(posedge clk) disable iff (rst)
                              out_valid |=> !out_valid)
               else $error("A2: out_valid high for 2 clocks");
  // A3: once a start is taken, ready drops (busy) on the next clock
  a_busy:    assert property (@(posedge clk) disable iff (rst)
                              start && ready |=> !ready)
               else $error("A3: ready did not drop after a start");
  // A4: latency: every result has its start exactly N + 1 clocks earlier (circular)
  //     or N clocks earlier (linear mode starts at i = 1)
  a_latency: assert property (@(posedge clk) disable iff (rst)
                              out_valid |-> $past(start && ready && !mode_cl, N + 1) ||
                                            $past(start && ready &&  mode_cl, N))
               else $error("A4: out_valid not N+1 (circular) / N (linear) clocks after a start");
  // A5: out_valid only in the DONE state, where ready is also 1
  a_done:    assert property (@(posedge clk) disable iff (rst)
                              out_valid |-> ready)
               else $error("A5: out_valid without ready");

endinterface
