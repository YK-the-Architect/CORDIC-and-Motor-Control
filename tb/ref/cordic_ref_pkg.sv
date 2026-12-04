// tb/ref/cordic_ref_pkg.sv : the reference model and the test vectors, shared by both testbenches.
//
// cordic_ref() computes, bit for bit, what both engines must return: same fold, same lanes
// (WIDTH + 2 headroom + G guard bits), same atan table, same x K constant, banker's rounding,
// saturation and ovf. It is written from the algorithm, not from the RTL, so a bug in the RTL
// shows up as a mismatch.
//
// get_vector(k) returns test vector k. It is a pure function of k (directed cases first, then a
// fixed hash), so tb_ref_ss and tb_ref_pipe see exactly the same inputs, in the same order, on
// any simulator.
package cordic_ref_pkg;

  localparam int W = 16, N = 16;
  localparam int G = $clog2(N) + 1;          // 5 guard bits, as in both engines
  localparam int IW = W + 2 + G;             // lane width
  localparam int F = W + 2;                  // fraction bits of K
  localparam int MAXV = (1 << (W - 1)) - 1, MINV = -(1 << (W - 1));
  localparam int ONE = 1 << (W - 2);         // 1.0 in Q2.14
  localparam int LIM = (7 * ONE) / 10;       // 0.7
  localparam int ZL = ((1 << (W - 1)) * 99) / 100;   // 0.99 in Q1.15
  localparam real PI = 3.14159265358979323846;

  localparam int NDIR = 24;                  // directed vectors, then hashed ones

  // ---------------------------------------------------------------- helpers
  function automatic longint sx(longint v, int n);            // n-bit two's complement wrap
    v = v & ((longint'(1) << n) - 1);
    return v[n - 1] ? v - (longint'(1) << n) : v;
  endfunction

  function automatic longint round_even(longint v, int s);    // banker's rounding of s bits
    longint q, g, below;
    if (s == 0) return v;
    q = v >>> s;
    g = (v >>> (s - 1)) & 1;
    below = v & ((longint'(1) << (s - 1)) - 1);
    return q + (g & (longint'(below != 0) | (q & 1)));
  endfunction

  function automatic longint clamp(longint v);
    return v > MAXV ? MAXV : (v < MINV ? MINV : v);
  endfunction

  function automatic longint atan_entry(int i);                // atan(2^-i), 2^(W+G) = 360 deg
    longint t;
    int ab;
    ab = W + G;
    t = longint'($atan(2.0 ** (-i)) / (2.0 * PI) * (2.0 ** 48));
    return (t + (longint'(1) << (48 - ab - 1))) >>> (48 - ab);
  endfunction

  // ---------------------------------------------------------------- reference model
  // cl = 1: linear (multiply, divide), 0: circular. rv = 1: vectoring, 0: rotation.
  function automatic void cordic_ref(input bit cl, input bit rv, input int x_in, input int y_in,
                                     input int z_in, output int x_o, output int y_o,
                                     output int z_o, output bit ovf);
    longint x, y, z, xn, yn, zn, ys, ang, xr, yr, zr, r, c_k, one_l, lo, hi;
    bit fold, neg, zhold, sigma;
    longint xi, yi, zi;
    c_k = longint'(0.6072529 * (2.0 ** F));
    one_l = longint'(1) << (W - 1 + G);
    lo = -(longint'(1) << (IW - 1));
    hi = longint'(1) << (IW - 1);
    xi = x_in; yi = y_in; zi = z_in;
    // 180 degree fold: rotation past +-90 deg, vectoring with x < 0; divide with x < 0 negates x, y
    if (cl) fold = 0;
    else if (rv) fold = xi < 0;
    else fold = (((zi >>> (W - 1)) ^ (zi >>> (W - 2))) & 1) != 0;
    neg = fold || (cl && rv && xi < 0);
    x = xi <<< G; y = yi <<< G;
    if (neg) begin x = -x; y = -y; end
    z = (fold ? sx(zi ^ (longint'(1) << (W - 1)), W) : zi) <<< G;
    zhold = !cl && rv && xi == 0 && yi == 0;                  // zero vector: angle stays z_in
    ovf = cl && rv && ((yi < 0 ? -yi : yi) >= (xi < 0 ? -xi : xi));   // divide out of range
    for (int i = (cl ? 1 : 0); i < N; i++) begin
      sigma = rv ? (y < 0) : (z >= 0);                       // 1 = subtract in the x and z lanes
      ys = cl ? 0 : (y >>> i);
      ang = cl ? (one_l >>> i) : atan_entry(i);
      r = sigma ? x - ys : x + ys;              if (r < lo || r >= hi) ovf = 1; xn = sx(r, IW);
      r = sigma ? y + (x >>> i) : y - (x >>> i); if (r < lo || r >= hi) ovf = 1; yn = sx(r, IW);
      r = sigma ? z - ang : z + ang;            if (r < lo || r >= hi) ovf = 1; zn = sx(r, IW);
      x = xn; y = yn;
      if (!zhold) z = zn;
    end
    // output stage: x K in circular mode, banker's rounding, saturation
    if (cl) begin xr = round_even(x, G); yr = round_even(y, G); end
    else begin xr = round_even(x * c_k, F + G); yr = round_even(y * c_k, F + G); end
    zr = round_even(z, G);
    if (clamp(xr) != xr || clamp(yr) != yr) ovf = 1;
    x_o = int'(clamp(xr));
    y_o = int'(clamp(yr));
    if (cl) begin
      if (clamp(zr) != zr) ovf = 1;
      z_o = int'(clamp(zr));
    end else z_o = int'(sx(zr, W));                            // an angle wraps, it never saturates
  endfunction

  // ---------------------------------------------------------------- test vectors
  function automatic int unsigned mix(int unsigned a);        // integer hash, same on every simulator
    a = a ^ (a >> 16); a = a * 32'h7feb352d;
    a = a ^ (a >> 15); a = a * 32'h846ca68b;
    a = a ^ (a >> 16);
    return a;
  endfunction

  function automatic int deg(real d);                          // angle in z: 2^16 = 360 deg
    return $rtoi(d / 360.0 * 65536.0 + (d >= 0 ? 0.5 : -0.5));
  endfunction

  function automatic int span(int unsigned h, int lo_v, int hi_v);   // lo_v .. hi_v
    return lo_v + int'(h % (hi_v - lo_v + 1));
  endfunction

  // vector k: mode bits and inputs. Directed cases cover every mode, the fold, the zero vector,
  // the divide range check and saturation; the rest are hashed, 3 in 4 in range, 1 in 4 full range.
  function automatic void get_vector(input int k, output bit cl, output bit rv,
                                     output int x, output int y, output int z);
    int unsigned h0, h1, h2, h3, h4;
    cl = 0; rv = 0; x = 0; y = 0; z = 0;
    case (k)
      0:  begin x = ONE / 2;  y = 0;         z = deg(30);    end                     // rotation, 30 deg
      1:  begin x = ONE / 2;  y = 0;         z = deg(-60);   end
      2:  begin x = LIM;      y = 0;         z = deg(90);    end
      3:  begin x = ONE / 2;  y = ONE / 4;   z = deg(135);   end                     // fold
      4:  begin x = ONE / 2;  y = 0;         z = deg(-170);  end                     // fold
      5:  begin x = ONE / 2;  y = ONE / 2;   z = MINV;       end                     // 180 deg
      6:  begin rv = 1; x = ONE / 2;  y = ONE / 2;  end                              // vectoring, 45 deg
      7:  begin rv = 1; x = -ONE / 2; y = ONE / 4;  end                              // x < 0: fold
      8:  begin rv = 1; x = 0;        y = -LIM;     end                              // -90 deg
      9:  begin rv = 1; x = 0;        y = 0;        z = 1234; end                    // zero vector
      10: begin rv = 1; x = MAXV;     y = MAXV;     end                              // saturates
      11: begin cl = 1; x = ONE / 2;  y = 0;        z = 1 << (W - 2); end            // 0.5 x 0.5
      12: begin cl = 1; x = -LIM;     y = ONE / 8;  z = -ZL;   end
      13: begin cl = 1; x = MAXV;     y = MAXV;     z = MAXV;  end                   // saturates
      14: begin cl = 1; rv = 1; x = ONE;      y = ONE / 4;  end                      // 0.25 / 1
      15: begin cl = 1; rv = 1; x = -ONE;     y = ONE / 4;  end                      // x < 0
      16: begin cl = 1; rv = 1; x = ONE / 2;  y = ONE / 2;  end                      // |y| = |x|: ovf
      17: begin cl = 1; rv = 1; x = 0;        y = 0;        end                      // divide by 0: ovf
      18: begin x = MAXV; y = MAXV; z = deg(45); end                                 // full scale
      19: begin x = MINV; y = MINV; z = deg(-45); end
      20: begin rv = 1; x = MINV; y = 0; end
      21: begin cl = 1; x = MINV; y = MINV; z = MINV; end
      22: begin x = 1; y = -1; z = 1; end                                            // 1 LSB inputs
      23: begin rv = 1; x = 1; y = 1; end
      default: begin
        h0 = mix(32'(k) * 5 + 1); h1 = mix(32'(k) * 5 + 2); h2 = mix(32'(k) * 5 + 3);
        h3 = mix(32'(k) * 5 + 4); h4 = mix(32'(k) * 5 + 5);
        cl = h0[1]; rv = h0[0];
        if (h0[3:2] == 2'b00) begin                                // full range
          x = span(h1, MINV, MAXV); y = span(h2, MINV, MAXV); z = span(h3, MINV, MAXV);
        end else if (!cl && !rv) begin                             // rotation, any angle
          x = span(h1, -LIM, LIM); y = span(h2, -LIM, LIM); z = span(h3, MINV, MAXV);
        end else if (!cl && rv) begin                              // vectoring, |x| >= 0.25
          x = span(h1, ONE / 4, LIM); if (h4[0]) x = -x;
          y = span(h2, -LIM, LIM);
        end else if (cl && !rv) begin                              // multiply, |z| <= 0.99
          x = span(h1, -LIM, LIM); y = span(h2, -LIM, LIM); z = span(h3, -ZL, ZL);
        end else begin                                             // divide, |y / x| <= 0.9
          x = span(h1, ONE / 2, ONE); if (h4[0]) x = -x;
          y = span(h2, -(45 * ONE) / 100, (45 * ONE) / 100);
          z = span(h3, -ZL / 10, ZL / 10);
        end
      end
    endcase
  endfunction

  function automatic string mode_name(bit cl, bit rv);
    return cl ? (rv ? "divide" : "multiply") : (rv ? "vectoring" : "rotation");
  endfunction

endpackage
