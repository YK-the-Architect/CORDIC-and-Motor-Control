// iterative_vif.sv : the signals of cordic_ss in one bundle.
// The testbench drives the inputs through it, and the reference model watches
// the same signals to work out what the DUT should produce.

interface cordic_if #(parameter int W = 16) (input logic clk);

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

endinterface
