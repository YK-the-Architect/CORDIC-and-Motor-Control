// tb/cov/cordic_cov.sv : functional coverage (SystemVerilog covergroups) for both engines.
//
// Bound into every cordic_ss and cordic_pipe, so any testbench that drives the engine fills the
// same coverage model. It answers "did the stimulus ever do X?" for the corners that matter:
//   cordic_ss    : every mode, value classes of x and y (extremes, +-1.0, zero), z in every
//                  octant and on the +-90 / +-180 degree fold edges, vectoring sign and origin
//                  cases, divide range classes (in range, |y| = |x|, out of range, x = 0),
//                  mode changes on consecutive operations, a start while busy, a start in the
//                  out_valid clock, every FSM state and transition, a reset in the middle of a
//                  run, every iteration index in each mode, and output ovf / saturation per mode.
//   cordic_pipe  : in and out handshake combinations, stall length, back to back run length,
//                  every tag value, mode and mode change per operation, skid entry in use.
//
// NEEDS a simulator with covergroup support (VCS: yes). Verilator ignores covergroups. See
// docs/assertions.md for how to turn the collection on and read the report.
module cordic_ss_cov #(
    parameter int WIDTH = 16,
    parameter int ITER = 16,
    parameter bit OUT_WAIT = 0
)(
    input logic clk, rst,
    input logic start, ready, mode_cl, mode_rv,
    input logic signed [WIDTH - 1 : 0] x_in, y_in, z_in,
    input logic out_valid, ovf,
    input logic signed [WIDTH - 1 : 0] x_corr, y_corr, z,
    input logic [1 : 0] state,
    input logic [$clog2(ITER) - 1 : 0] i,
    input logic cl_reg, rv_reg
);
    localparam logic signed [WIDTH - 1 : 0] MAXV = (WIDTH'(1) << (WIDTH - 1)) - 1;
    localparam logic signed [WIDTH - 1 : 0] MINV = WIDTH'(1) << (WIDTH - 1);
    localparam logic signed [WIDTH - 1 : 0] ONE  = WIDTH'(1) << (WIDTH - 2);     // 1.0 in Q2.(W-2)
    localparam logic signed [WIDTH - 1 : 0] Q90  = WIDTH'(1) << (WIDTH - 2);     // +90 degrees as a binary angle

    logic take, start_req;        // start_req: 'start' is a built-in covergroup method name
    assign start_req = start;
    assign take = start && ready;

    function automatic int unsigned iabs(input logic signed [WIDTH - 1 : 0] v);
        int w;
        w = int'(v);
        return w < 0 ? -w : w;
    endfunction

    // previous taken operation's mode, to see every mode-to-mode change
    logic [1:0] prev_mode;
    logic prev_valid;
    always_ff @(posedge clk) begin
        if (rst) begin prev_mode <= '0; prev_valid <= 1'b0; end
        else if (take) begin prev_mode <= {mode_cl, mode_rv}; prev_valid <= 1'b1; end
    end

    // ---- inputs, sampled when an operation is taken ------------------------------------------
    covergroup cg_inputs @(posedge clk iff (take && !rst));
        option.per_instance = 1;
        cp_mode: coverpoint {mode_cl, mode_rv} {
            bins circ_rot = {2'b00};
            bins circ_vec = {2'b01};
            bins lin_rot  = {2'b10};     // multiply
            bins lin_vec  = {2'b11};     // divide
        }
        cp_x: coverpoint x_in {
            bins min     = {MINV};
            bins neg_big = {[MINV + 1 : -ONE - 1]};
            bins neg_one = {-ONE};
            bins neg_sml = {[-ONE + 1 : -1]};
            bins zero    = {0};
            bins pos_sml = {[1 : ONE - 1]};
            bins pos_one = {ONE};
            bins pos_big = {[ONE + 1 : MAXV - 1]};
            bins max     = {MAXV};
        }
        cp_y: coverpoint y_in {
            bins min     = {MINV};
            bins neg_big = {[MINV + 1 : -ONE - 1]};
            bins neg_one = {-ONE};
            bins neg_sml = {[-ONE + 1 : -1]};
            bins zero    = {0};
            bins pos_sml = {[1 : ONE - 1]};
            bins pos_one = {ONE};
            bins pos_big = {[ONE + 1 : MAXV - 1]};
            bins max     = {MAXV};
        }
        // z as an angle: every octant (top 3 bits), plus the fold edges and the exact axes
        cp_z_oct: coverpoint z_in[WIDTH - 1 : WIDTH - 3] { bins oct[] = {[0 : 7]}; }
        cp_z_edge: coverpoint z_in {
            bins zero      = {0};
            bins plus90    = {Q90};
            bins minus90   = {-Q90};
            bins plus90m1  = {Q90 - 1};      // just inside the fold
            bins minus90m1 = {-Q90 + 1};
            bins plus90p1  = {Q90 + 1};      // just outside the fold
            bins minus90p1 = {-Q90 - 1};
            bins half_turn = {MINV};         // +-180 degrees
            bins zmax      = {MAXV};
            bins other     = default;
        }
        cp_x_sign: coverpoint (x_in < 0 ? 2'd0 : x_in == 0 ? 2'd1 : 2'd2) { bins neg = {0}; bins zero = {1}; bins pos = {2}; }
        cp_y_sign: coverpoint (y_in < 0 ? 2'd0 : y_in == 0 ? 2'd1 : 2'd2) { bins neg = {0}; bins zero = {1}; bins pos = {2}; }
        // divide range (linear vectoring): |y| against |x|
        cp_div: coverpoint (iabs(x_in) == 0 ? 2'd0 : iabs(y_in) < iabs(x_in) ? 2'd1 : iabs(y_in) == iabs(x_in) ? 2'd2 : 2'd3) iff (mode_cl && mode_rv) {
            bins x_zero   = {0};
            bins in_range = {1};
            bins equal    = {2};
            bins too_big  = {3};
        }
        // the corners together
        x_by_mode: cross cp_mode, cp_x;
        y_by_mode: cross cp_mode, cp_y;
        z_by_mode: cross cp_mode, cp_z_oct {
            ignore_bins vec = binsof(cp_mode.circ_vec) || binsof(cp_mode.lin_vec);   // z_in is a start value there, not a stimulus
        }
        z_edge_rot: cross cp_mode, cp_z_edge {
            ignore_bins not_circ_rot = !binsof(cp_mode.circ_rot);
        }
        vec_signs: cross cp_mode, cp_x_sign, cp_y_sign {
            ignore_bins rotation = binsof(cp_mode.circ_rot) || binsof(cp_mode.lin_rot);
        }
        // a mode change from one operation to the next, every ordered pair
        cp_prev: coverpoint prev_mode iff (prev_valid) { bins m[] = {[0 : 3]}; }
        mode_change: cross cp_prev, cp_mode;
    endgroup

    // ---- handshake and FSM, every clock ------------------------------------------------------
    covergroup cg_fsm @(posedge clk iff (!rst));
        option.per_instance = 1;
        cp_state: coverpoint state {
            bins idle = {2'd0};
            bins exe  = {2'd1};
            bins done = {2'd2};
            bins hold = {2'd3} iff (OUT_WAIT);
            bins idle_to_exe = (2'd0 => 2'd1);
            bins exe_to_done = (2'd1 => 2'd2) iff (!OUT_WAIT);
            bins exe_to_hold = (2'd1 => 2'd3) iff (OUT_WAIT);
            bins hold_to_done = (2'd3 => 2'd2) iff (OUT_WAIT);
            bins done_to_idle = (2'd2 => 2'd0);
            bins done_to_exe_b2b = (2'd2 => 2'd1);      // back to back
            illegal_bins idle_to_done = (2'd0 => 2'd2);
        }
        cp_start_state: coverpoint {start_req, state} {
            bins start_idle = {3'b1_00};
            bins start_exe  = {3'b1_01};     // ignored: busy
            bins start_done = {3'b1_10};     // back to back
            bins start_hold = {3'b1_11} iff (OUT_WAIT);
            bins idle_no_start = {3'b0_00};
        }
        cp_iter: coverpoint i iff (state == 2'd1) { bins idx[] = {[0 : ITER - 1]}; }
        iter_by_mode: cross cp_iter, cl_reg {
            ignore_bins linear_i0 = binsof(cl_reg) intersect {1} && binsof(cp_iter) intersect {0};
        }
        iter_by_rv: cross cp_iter, rv_reg;
    endgroup

    // reset in the middle of a run: sampled on the clock where rst is high
    covergroup cg_reset @(posedge clk);
        option.per_instance = 1;
        cp_rst_state: coverpoint state iff (rst) {
            bins in_idle = {2'd0};
            bins in_exe  = {2'd1};      // reset mid run
            bins in_done = {2'd2};
            bins in_hold = {2'd3} iff (OUT_WAIT);
        }
    endgroup

    // ---- outputs, sampled when out_valid -----------------------------------------------------
    covergroup cg_outputs @(posedge clk iff (out_valid && !rst));
        option.per_instance = 1;
        cp_mode_o: coverpoint {cl_reg, rv_reg} {
            bins circ_rot = {2'b00}; bins circ_vec = {2'b01}; bins lin_rot = {2'b10}; bins lin_vec = {2'b11};
        }
        cp_ovf: coverpoint ovf { bins clear = {0}; bins set = {1}; }
        ovf_by_mode: cross cp_mode_o, cp_ovf;
        cp_x_out: coverpoint x_corr { bins min = {MINV}; bins max = {MAXV}; bins mid = default; }
        cp_y_out: coverpoint y_corr { bins min = {MINV}; bins max = {MAXV}; bins mid = default; }
        cp_z_out: coverpoint z      { bins min = {MINV}; bins max = {MAXV}; bins mid = default; }
        x_sat_by_mode: cross cp_mode_o, cp_x_out;
        y_sat_by_mode: cross cp_mode_o, cp_y_out;
        z_sat_by_mode: cross cp_mode_o, cp_z_out;
    endgroup

    cg_inputs  u_cg_inputs  = new();
    cg_fsm     u_cg_fsm     = new();
    cg_reset   u_cg_reset   = new();
    cg_outputs u_cg_outputs = new();
endmodule

bind cordic_ss cordic_ss_cov #(.WIDTH(WIDTH), .ITER(ITER), .OUT_WAIT(OUT_WAIT)) u_cordic_ss_cov (
    .clk, .rst, .start, .ready, .mode_cl, .mode_rv, .x_in, .y_in, .z_in, .out_valid, .ovf,
    .x_corr, .y_corr, .z,
    .state(u_control.state), .i(i),
    .cl_reg(u_control.mode_cl_reg), .rv_reg(u_control.mode_rv_reg)
);


// ============================================================================================
module cordic_pipe_cov #(
    parameter int WIDTH = 16,
    parameter int TAG_W = 4
)(
    input logic clk, rst,
    input logic in_valid, in_ready, out_valid, out_ready,
    input logic mode_cl, mode_rv,
    input logic [TAG_W - 1 : 0] in_tag,
    input logic signed [WIDTH - 1 : 0] x_in, y_in,
    input logic ovf,
    input logic s_v
);
    logic in_take, out_take;
    assign in_take  = in_valid && in_ready;
    assign out_take = out_valid && out_ready;

    // run lengths, in clocks
    int unsigned stall_len = 0, b2b_len = 0, bubble_len = 0;
    logic [1:0] prev_mode;
    logic prev_take;
    always_ff @(posedge clk) begin
        if (rst) begin stall_len <= 0; b2b_len <= 0; bubble_len <= 0; prev_take <= 1'b0; prev_mode <= '0; end
        else begin
            stall_len  <= (out_valid && !out_ready) ? stall_len + 1 : 0;
            b2b_len    <= in_take ? b2b_len + 1 : 0;
            bubble_len <= !in_take ? bubble_len + 1 : 0;
            prev_take  <= in_take;
            if (in_take) prev_mode <= {mode_cl, mode_rv};
        end
    end

    covergroup cg_handshake @(posedge clk iff (!rst));
        option.per_instance = 1;
        cp_in:  coverpoint {in_valid, in_ready} {
            bins idle = {2'b00}; bins stalled_input = {2'b10}; bins taken = {2'b11};
            bins ready_no_valid = {2'b01};
        }
        cp_out: coverpoint {out_valid, out_ready} {
            bins idle = {2'b00}; bins waiting = {2'b10}; bins taken = {2'b11}; bins ready_no_valid = {2'b01};
        }
        in_x_out: cross cp_in, cp_out;
        cp_skid: coverpoint s_v { bins empty = {0}; bins used = {1}; }
        skid_x_in: cross cp_skid, cp_in;
        // how long a stall lasted when it ended, and how long a back to back run lasted
        cp_stall_len: coverpoint stall_len iff (out_valid && out_ready && stall_len != 0) {
            bins len1 = {1}; bins len2 = {2}; bins len3_4 = {[3 : 4]}; bins len5_8 = {[5 : 8]}; bins long_stall = {[9 : $]};
        }
        cp_b2b_len: coverpoint b2b_len iff (!in_take && b2b_len != 0) {
            bins run1 = {1}; bins run2 = {2}; bins run3_8 = {[3 : 8]}; bins run9_32 = {[9 : 32]}; bins long_run = {[33 : $]};
        }
        cp_bubble_len: coverpoint bubble_len iff (in_take && bubble_len != 0) {
            bins gap1 = {1}; bins gap2 = {2}; bins gap3_8 = {[3 : 8]}; bins long_gap = {[9 : $]};
        }
    endgroup

    covergroup cg_ops @(posedge clk iff (in_take && !rst));
        option.per_instance = 1;
        cp_tag: coverpoint in_tag { bins t[] = {[0 : (1 << TAG_W) - 1]}; }
        cp_mode: coverpoint {mode_cl, mode_rv} {
            bins circ_rot = {2'b00}; bins circ_vec = {2'b01}; bins lin_rot = {2'b10}; bins lin_vec = {2'b11};
        }
        cp_prev: coverpoint prev_mode iff (prev_take) { bins m[] = {[0 : 3]}; }
        mode_change_b2b: cross cp_prev, cp_mode;      // mode changes on consecutive clocks
        cp_div_bad: coverpoint (mode_cl && mode_rv && (x_in == 0)) { bins x_zero_div = {1}; bins other = {0}; }
    endgroup

    covergroup cg_results @(posedge clk iff (out_take && !rst));
        option.per_instance = 1;
        cp_ovf: coverpoint ovf { bins clear = {0}; bins set = {1}; }
    endgroup

    cg_handshake u_cg_handshake = new();
    cg_ops       u_cg_ops       = new();
    cg_results   u_cg_results   = new();
endmodule

bind cordic_pipe cordic_pipe_cov #(.WIDTH(WIDTH), .TAG_W(TAG_W)) u_cordic_pipe_cov (
    .clk, .rst, .in_valid, .in_ready, .out_valid, .out_ready, .mode_cl, .mode_rv, .in_tag,
    .x_in, .y_in, .ovf, .s_v
);
