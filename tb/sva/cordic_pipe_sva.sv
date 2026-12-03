// tb/sva/cordic_pipe_sva.sv : SystemVerilog assertions for the pipelined engine (rtl/cordic_pipe.sv).
//
// Bound into every instance of cordic_pipe. They check the valid/ready contract, which the
// result-compare testbenches only see indirectly:
//   1. reset: nothing valid, input ready
//   2. stall: while out_valid && !out_ready the result and its tag hold and out_valid stays up
//   3. latency: a result never leaves earlier than LAT = popcount(CUTS) + 1 clocks after its
//      operation was taken, and with no stall in between it leaves exactly LAT clocks later
//   4. nothing is dropped, invented or reordered: a queue of tags (written on in_valid &&
//      in_ready, read on out_valid && out_ready) must match every result's tag, in order
//   5. buffering never exceeds the pipeline depth plus the output register and the skid entry
//   6. white box: in_ready is the inverse of the skid flag, which only fills while the output is stalled
module cordic_pipe_sva #(
    parameter int WIDTH = 16,
    parameter int TAG_W = 4,
    parameter int ITER = 16,
    parameter logic [ITER + 3 : 0] CUTS = '1,
    parameter bit STALL = 1
)(
    input logic clk, rst,
    input logic in_valid, in_ready, out_valid, out_ready,
    input logic [TAG_W - 1 : 0] in_tag, out_tag,
    input logic signed [WIDTH - 1 : 0] x_corr, y_corr, z,
    input logic ovf,
    input logic m_v, s_v
);
    localparam int LAT = $countones(CUTS) + 1;

    int unsigned cnt = 0, nsc = 0;     // clocks since reset, clocks since the last stall (both saturate)
    logic seen_rst = 1'b0;
    logic in_take, out_take, stalled;
    assign in_take  = in_valid && in_ready && !rst;
    assign out_take = out_valid && out_ready;
    assign stalled  = !in_ready || (out_valid && !out_ready);
    always_ff @(posedge clk) begin
        if (rst) begin cnt <= 0; nsc <= 0; seen_rst <= 1'b1; end
        else begin
            if (cnt != 32'hFFFF) cnt <= cnt + 1;
            if (stalled) nsc <= 0;
            else if (nsc != 32'hFFFF) nsc <= nsc + 1;
        end
    end
    `define CK @(posedge clk) disable iff (rst || !seen_rst)

    // ---- 1. reset ---------------------------------------------------------------------------
    a_reset: assert property (@(posedge clk) $past(rst) |-> !out_valid && in_ready)
             else $error("cordic_pipe: after reset nothing is valid and input must be ready");

    // ---- 2. stall holds the result ------------------------------------------------------------
    if (STALL) begin : g_stall
        a_stall_hold: assert property (`CK (out_valid && !out_ready) |=> out_valid && $stable({x_corr, y_corr, z, ovf, out_tag}))
                      else $error("cordic_pipe: result or tag changed (or dropped) while the consumer stalled");
        a_skid_in:    assert property (`CK in_ready == !s_v)
                      else $error("cordic_pipe: in_ready must be the inverse of the skid flag");
        a_skid_m:     assert property (`CK s_v |-> m_v)
                      else $error("cordic_pipe: skid entry used while the output register is empty");
        a_skid_drain: assert property (`CK (s_v && out_ready) |=> !s_v)
                      else $error("cordic_pipe: skid entry not drained when the consumer took a result");
        a_notready:   assert property (`CK !in_ready |-> out_valid)
                      else $error("cordic_pipe: input stalled with no result waiting");
    end else begin : g_nostall
        a_always_ready: assert property (`CK in_ready)
                        else $error("cordic_pipe: STALL = 0 must always be ready");
    end

    // ---- 3. exact latency, free running ---------------------------------------------------------
    a_lat_exact: assert property (`CK (nsc >= LAT && cnt >= LAT && $past(in_take, LAT)) |-> out_valid)
                 else $error("cordic_pipe: result not out exactly LAT clocks after its operation");

    // ---- 4 and 5. in order, nothing dropped or invented, never too early -------------------------
    logic [TAG_W - 1 : 0] tag_q [$];
    longint unsigned cyc_q [$];
    longint unsigned cyc = 0;
    always @(posedge clk) begin
        cyc <= cyc + 1;
        if (rst) begin
            tag_q.delete();
            cyc_q.delete();
        end else if (seen_rst) begin
            if (out_valid) begin
                if (tag_q.size() == 0) begin
                    $error("cordic_pipe: out_valid with no operation in flight (invented result)");
                end else if (out_ready) begin
                    if (tag_q[0] !== out_tag)
                        $error("cordic_pipe: tag %0d out of order, expected %0d (dropped or reordered)", out_tag, tag_q[0]);
                    if (cyc - cyc_q[0] < LAT)
                        $error("cordic_pipe: result after only %0d clocks, minimum is %0d", cyc - cyc_q[0], LAT);
                    void'(tag_q.pop_front());
                    void'(cyc_q.pop_front());
                end
            end
            if (in_valid && in_ready) begin
                tag_q.push_back(in_tag);
                cyc_q.push_back(cyc);
            end
            if (tag_q.size() > LAT + 2)
                $error("cordic_pipe: %0d operations in flight, more than the pipeline can hold", tag_q.size());
        end
    end

    // ---- corner cases that must be reached ---------------------------------------------------------
    c_stall:    cover property (`CK out_valid && !out_ready);
    c_skid:     cover property (`CK s_v);
    c_b2b:      cover property (`CK in_valid && in_ready && $past(in_valid && in_ready));
    c_bubble:   cover property (`CK !in_valid && $past(in_valid && in_ready));
    c_full:     cover property (`CK s_v && in_valid);
`undef CK
endmodule

bind cordic_pipe cordic_pipe_sva #(.WIDTH(WIDTH), .TAG_W(TAG_W), .ITER(ITER), .CUTS(CUTS), .STALL(STALL)) u_cordic_pipe_sva (
    .clk, .rst, .in_valid, .in_ready, .out_valid, .out_ready, .in_tag, .out_tag,
    .x_corr, .y_corr, .z, .ovf, .m_v, .s_v
);
