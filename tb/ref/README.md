# Reference-model testbenches

One reference model and two testbenches, one per engine, with the same inputs and the same checks.

| File | What it is |
|---|---|
| `cordic_ref_pkg.sv` | `cordic_ref()`: bit-exact SystemVerilog reference model, written from the algorithm (fold, W + 2 + G lanes, atan table, x K, banker's rounding, saturation, ovf). `get_vector(k)`: the shared vector set, 24 directed cases then hashed vectors (3 in 4 in range, 1 in 4 full range), the same on every simulator. |
| `tb_ref_ss.sv` | `cordic_ss` (iterative, start/ready) against the reference. |
| `tb_ref_pipe.sv` | `cordic_pipe` (pipelined, valid/ready) against the reference, a new operation offered every clock, consumer not ready on about 25% of clocks; results must come out once each, in order (tag). Any depth with `-pvalue+tb_ref_pipe.CUTS=...` (VCS) or `-GCUTS=...` (Verilator). |

Every result (x_corr, y_corr, z, ovf) must equal the reference exactly. Options: `+NV=<vectors>` (default 5000), `+STALL=<percent>` (pipeline only, default 25).

## Run (VCS)

    vcs -full64 -sverilog -timescale=1ns/1ps tb/ref/cordic_ref_pkg.sv rtl/*.sv tb/ref/tb_ref_ss.sv   -top tb_ref_ss   -o simv_ss   && ./simv_ss +NV=20000
    vcs -full64 -sverilog -timescale=1ns/1ps tb/ref/cordic_ref_pkg.sv rtl/*.sv tb/ref/tb_ref_pipe.sv -top tb_ref_pipe -o simv_pipe && ./simv_pipe +NV=20000 +STALL=25

## Run (Verilator)

    verilator --binary --timing --top-module tb_ref_ss   tb/ref/cordic_ref_pkg.sv rtl/*.sv tb/ref/tb_ref_ss.sv   && ./obj_dir/Vtb_ref_ss +NV=20000
    verilator --binary --timing --top-module tb_ref_pipe tb/ref/cordic_ref_pkg.sv rtl/*.sv tb/ref/tb_ref_pipe.sv && ./obj_dir/Vtb_ref_pipe +NV=20000

## Results (VCS U-2023.03, lab machine, Dec 3)

- tb_ref_ss: 20,000 vectors, 20,000 passed, 0 failed.
- tb_ref_pipe: 20,000 vectors, 6,595 stalled clocks, 20,000 passed, 0 failed.
- The reference catches small errors: with the gain constant changed from 0.6072529 to 0.6073 in `error_correction.sv`, tb_ref_ss reports 750 of 2,000 results wrong.
