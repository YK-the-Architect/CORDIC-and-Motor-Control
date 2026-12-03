// tb/sva/cordic_ss_sva.sv : SystemVerilog assertions for the iterative engine (rtl/cordic_ss.sv).
//
// Bound into every instance of cordic_ss. What they prove, on every clock of every test:
//   1. reset: ready, no out_valid, no ovf
//   2. protocol: out_valid is one clock, only while ready; a taken start makes ready fall
//   3. latency is exact: N + 1 clocks (circular) or N clocks (linear), +1 with OUT_WAIT,
//      and out_valid never appears without a start that is exactly that old
//   4. ovf is set at once for a divide with |y| >= |x| (computed here with plain integer math,
//      not copied from the RTL) and is sticky until the next start
//   5. lanes hold their value on any clock where the enable is low
//   6. the result is not X when out_valid is high (matters in VCS, which has 4 states)
//   7. convergence: when out_valid rises, the residual is small (rotation: |z| near 0,
//      vectoring: |y| near 0, linear vectoring in range: |y| near 0). This catches a datapath
//      that "runs" but does not converge, independent of any reference model.
module cordic_ss_sva #(
    parameter int WIDTH = 8,
    parameter int ITER = 8,
    parameter int G = 4,
    parameter bit OUT_WAIT = 0
)(
    input logic clk, rst, start, mode_cl, mode_rv,
    input logic signed [WIDTH - 1 : 0] x_in, y_in, z_in,
    input logic out_valid, ready, ovf,
    input logic signed [WIDTH - 1 : 0] x_corr, y_corr, z,
    input logic en, ovf_hold,
    input logic signed [WIDTH + 2 + G - 1 : 0] x_lane, y_lane, z_lane,
    input logic cl_reg, rv_reg
);
    localparam int IW = WIDTH + 2 + G;
    localparam int LC = ITER + 1 + (OUT_WAIT ? 1 : 0);   // circular latency
    localparam int LL = ITER + (OUT_WAIT ? 1 : 0);       // linear latency

    // consecutive clocks without reset (saturates), and "a reset has happened"
    int unsigned cnt = 0;
    logic seen_rst = 1'b0;
    always_ff @(posedge clk) begin
        if (rst) begin cnt <= 0; seen_rst <= 1'b1; end
        else if (cnt != 32'hFFFF) cnt <= cnt + 1;
    end
    `define CK @(posedge clk) disable iff (rst || !seen_rst)

    logic take, take_c, take_l;
    assign take   = start && ready && !rst;
    assign take_c = take && !mode_cl;
    assign take_l = take && mode_cl;

    // |y_in| >= |x_in| in plain integer math (independent of the RTL's mag function)
    function automatic logic div_range_bad(input logic signed [WIDTH - 1 : 0] xv, yv);
        int ax, ay;
        ax = int'(xv); if (ax < 0) ax = -ax;
        ay = int'(yv); if (ay < 0) ay = -ay;
        return ay >= ax;
    endfunction

    // ---- 1. reset ----------------------------------------------------------------------------
    a_reset: assert property (@(posedge clk) $past(rst) |-> ready && !out_valid && !ovf)
             else $error("cordic_ss: after reset the engine must be idle with no result and no ovf");

    // ---- 2. handshake ------------------------------------------------------------------------
    a_ov_one:   assert property (`CK out_valid |=> !out_valid || $past(start))
                else $error("cordic_ss: out_valid must last one clock");
    a_ov_ready: assert property (`CK out_valid |-> ready)
                else $error("cordic_ss: ready must be high with out_valid");
    a_busy:     assert property (`CK take |=> !ready)
                else $error("cordic_ss: ready must fall after a taken start");

    // ---- 3. exact latency --------------------------------------------------------------------
    a_lat_c: assert property (`CK (cnt >= LC && $past(take_c, LC)) |-> out_valid)
             else $error("cordic_ss: circular result not out exactly N + 1 (+OUT_WAIT) clocks after start");
    a_lat_l: assert property (`CK (cnt >= LL && $past(take_l, LL)) |-> out_valid)
             else $error("cordic_ss: linear result not out exactly N (+OUT_WAIT) clocks after start");
    a_lat_none: assert property (`CK out_valid |-> (cnt >= LC && $past(take_c, LC)) || (cnt >= LL && $past(take_l, LL)))
             else $error("cordic_ss: out_valid without a start of the right age");

    // ---- 4. ovf ------------------------------------------------------------------------------
    a_ovf_init:   assert property (`CK take |=> ovf_hold == $past(mode_cl && mode_rv && div_range_bad(x_in, y_in)))
                  else $error("cordic_ss: divide range flag wrong at start");
    a_ovf_sticky: assert property (`CK (ovf_hold && !take) |=> ovf_hold)
                  else $error("cordic_ss: ovf must hold until the next start");

    // zero vector in circular vectoring has no angle: z must come back exactly as z_in
    a_zero_vec: assert property (`CK (out_valid && cnt >= LC && $past(take_c && mode_rv && x_in == 0 && y_in == 0, LC)) |-> z == $past(z_in, LC))
                else $error("cordic_ss: zero vector must return z_in unchanged");

    // ---- 5. lanes hold when the enable is low -------------------------------------------------
    a_hold: assert property (`CK !en |=> $stable({x_lane, y_lane, z_lane}))
            else $error("cordic_ss: lanes changed on a clock without enable");

    // ---- 6. no X on a valid result ------------------------------------------------------------
    a_known: assert property (`CK out_valid |-> !$isunknown({x_corr, y_corr, z, ovf}))
             else $error("cordic_ss: X or Z on a valid result");

    // ---- 7. convergence at out_valid ----------------------------------------------------------
    // residual angle after ITER circular iterations is at most atan(2^-(ITER-1)); in z lane units
    // (2^(WIDTH+G) per turn) plus about one LSB of table rounding per iteration
    localparam longint ANG_TOL = longint'((2.0 ** (WIDTH + G - ITER + 1)) / (2.0 * 3.14159265358979)) + ITER + 2;
    function automatic longint labs(input longint v);
        return v < 0 ? -v : v;
    endfunction
    a_conv_rot: assert property (`CK (out_valid && !cl_reg && !rv_reg) |-> labs(longint'(z_lane)) <= ANG_TOL)
                else $error("cordic_ss: circular rotation did not drive z to zero");
    // vectoring: y shrinks by about 2^-(ITER-1) of x; add a few LSB of shift truncation per iteration
    a_conv_vec: assert property (`CK (out_valid && rv_reg && !ovf) |-> labs(longint'(y_lane)) <= (labs(longint'(x_lane)) >>> (ITER - 1)) + 2 * ITER + 2)
                else $error("cordic_ss: vectoring did not drive y to zero");

    // ---- corner cases that must be reached ----------------------------------------------------
    c_div_bad:  cover property (`CK out_valid && rv_reg && cl_reg && ovf);
    c_sat:      cover property (`CK out_valid && ovf && !(cl_reg && rv_reg));
    c_b2b:      cover property (`CK out_valid && start);
    c_lin_done: cover property (`CK out_valid && cl_reg);
`undef CK
endmodule

bind cordic_ss cordic_ss_sva #(.WIDTH(WIDTH), .ITER(ITER), .G(G), .OUT_WAIT(OUT_WAIT)) u_cordic_ss_sva (
    .clk, .rst, .start, .mode_cl, .mode_rv, .x_in, .y_in, .z_in, .out_valid, .ready, .ovf,
    .x_corr, .y_corr, .z, .en, .ovf_hold,
    .x_lane(x), .y_lane(y), .z_lane(z_lane),
    .cl_reg(u_control.mode_cl_reg), .rv_reg(u_control.mode_rv_reg)
);
