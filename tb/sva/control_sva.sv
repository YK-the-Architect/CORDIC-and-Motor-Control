// tb/sva/control_sva.sv : SystemVerilog assertions for the control FSM (rtl/control.sv).
//
// Bound into every instance of `control`, so every testbench that uses the engine (and every
// regression group) checks these rules on every clock, with no change to the RTL or the tests.
// This is a white box check: it looks at the state register and the mode registers inside
// control. The rules are written as the spec of the FSM, not copied from the RTL equations:
//   IDLE -> EXE on a start, EXE counts i, EXE -> DONE (or HOLD -> DONE) after the last
//   iteration, DONE -> IDLE, or DONE -> EXE on a start in the out_valid clock (back to back).
//
// Style: every property is "backward looking" ($past) or single clock, so they run unchanged
// in Verilator (--assert) and in VCS.
module control_sva #(
    parameter int ITER = 8,
    parameter bit OUT_WAIT = 0
)(
    input logic clk, rst,
    input logic y_msb, z_msb,
    input logic mode_cl, mode_rv, start,
    input logic init, en, sigma, m, out_valid, scale_en, ready,
    input logic [$clog2(ITER) - 1 : 0] i,
    input logic [1 : 0] state,
    input logic mode_cl_reg, mode_rv_reg
);
    localparam logic [1:0] IDLE = 2'd0, EXE = 2'd1, DONE = 2'd2, HOLD = 2'd3;
    localparam int IB = $clog2(ITER);

    // assertions only count after the first reset has been seen (state is X before that)
    logic seen_rst = 1'b0;
    always_ff @(posedge clk) if (rst) seen_rst <= 1'b1;

    // each property names its clock and reset (older tools lack default disable iff)
    `define CK @(posedge clk) disable iff (rst || !seen_rst)

    logic take;
    assign take = start && ready;

    // ---- outputs are a pure function of the state ------------------------------------------
    a_ready:     assert property (`CK ready == (state == IDLE || state == DONE))
                 else $error("control: ready does not match state");
    a_out_valid: assert property (`CK out_valid == (state == DONE))
                 else $error("control: out_valid is not exactly the DONE state");
    a_init:      assert property (`CK init == take)
                 else $error("control: init must be a start taken while ready");
    a_en:        assert property (`CK en == (state == EXE || take))
                 else $error("control: lane enable must be EXE or a start taken");
    a_m:         assert property (`CK m == (state == EXE && !mode_cl_reg))
                 else $error("control: m must be 1 only in EXE and circular");
    a_scale:     assert property (`CK scale_en == (state == DONE && !mode_cl_reg))
                 else $error("control: scale_en must be 1 only in DONE and circular");

    // ---- direction rule: rotation drives z to 0, vectoring drives y to 0 ----------------------
    a_sigma_exe: assert property (`CK state == EXE |-> sigma == (mode_rv_reg ? y_msb : !z_msb))
                 else $error("control: wrong sigma rule in EXE");
    a_sigma_off: assert property (`CK state != EXE |-> !sigma)
                 else $error("control: sigma must be 0 outside EXE");

    // ---- state transitions ----------------------------------------------------------------
    a_idle_stay: assert property (`CK state == IDLE && !start |=> state == IDLE)
                 else $error("control: left IDLE without a start");
    a_start:     assert property (`CK take |=> state == EXE)
                 else $error("control: a taken start did not enter EXE");
    a_busy_ignores: assert property (`CK (state == EXE || state == HOLD) |=> state != IDLE || $past(rst))
                 else $error("control: fell back to IDLE in the middle of a run");
    a_done_next: assert property (`CK state == DONE && !start |=> state == IDLE)
                 else $error("control: DONE without start must go to IDLE");
    a_done_len:  assert property (`CK state == DONE |=> state != DONE)
                 else $error("control: DONE lasts exactly one clock");
    a_hold:      assert property (`CK state == HOLD |-> OUT_WAIT)
                 else $error("control: HOLD reached with OUT_WAIT = 0");
    a_hold_next: assert property (`CK state == HOLD |=> state == DONE)
                 else $error("control: HOLD must be followed by DONE");

    // ---- the iteration counter ---------------------------------------------------------------
    a_cnt_start: assert property (`CK take |=> i == ($past(mode_cl) ? IB'(1) : IB'(0)))
                 else $error("control: counter must start at 0 (circular) or 1 (linear)");
    a_cnt_step:  assert property (`CK state == EXE |=> i == IB'($past(i) + 1))
                 else $error("control: counter must step by 1 in EXE");
    a_exe_last:  assert property (`CK state == EXE && i == IB'(ITER - 1) |=> state == (OUT_WAIT ? HOLD : DONE))
                 else $error("control: EXE must end right after i = ITER - 1");
    a_exe_stay:  assert property (`CK state == EXE && i != IB'(ITER - 1) |=> state == EXE)
                 else $error("control: EXE ended early");
    a_lin_no_i0: assert property (`CK state == EXE && mode_cl_reg |-> i != '0)
                 else $error("control: linear mode must never run iteration 0");

    // ---- mode registers: loaded only by a taken start, held otherwise -----------------------
    a_mode_load: assert property (`CK take |=> mode_cl_reg == $past(mode_cl) && mode_rv_reg == $past(mode_rv))
                 else $error("control: mode registers did not load the pins");
    a_mode_hold: assert property (`CK !take |=> $stable({mode_cl_reg, mode_rv_reg}))
                 else $error("control: mode registers changed without a start");

    // ---- corner cases that must be reached (cover) --------------------------------------------
    c_b2b:       cover property (`CK state == DONE && start);
    c_ignored:   cover property (`CK state == EXE && start);
    c_ign_hold:  cover property (`CK state == HOLD && start);
    c_lin_run:   cover property (`CK take && mode_cl);
    c_vec_run:   cover property (`CK take && mode_rv);
    c_rst_mid:   cover property (@(posedge clk) disable iff (!seen_rst) rst && state == EXE);
`undef CK
endmodule

bind control control_sva #(.ITER(ITER), .OUT_WAIT(OUT_WAIT)) u_control_sva (
    .clk, .rst, .y_msb, .z_msb, .mode_cl, .mode_rv, .start,
    .init, .en, .sigma, .m, .out_valid, .scale_en, .ready, .i,
    .state(state), .mode_cl_reg(mode_cl_reg), .mode_rv_reg(mode_rv_reg)
);
