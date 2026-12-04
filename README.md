# CORDIC-and-Motor-Control

Parameterized fixed-point CORDIC engine in SystemVerilog, in two versions with the same arithmetic: an iterative engine and a pipelined engine. Rotation, vectoring, multiply and divide; 16-bit inputs, 16 iterations, 5 guard bits.

| Folder | What is in it |
|---|---|
| `rtl/` | `cordic_ss.sv` (iterative, start/ready, one iteration per clock) and `cordic_pipe.sv` (pipelined, valid/ready, one result per clock), and the blocks they use |
| `tb/ref/` | One SystemVerilog reference model (`cordic_ref_pkg.sv`) and two testbenches with the same vectors and checks: `tb_ref_ss.sv` and `tb_ref_pipe.sv` (`tb/ref/README.md`) |
| `syn/` | Constraints (SDC), Design Compiler and Fusion Compiler scripts, gate-level simulation, synthesis results (`syn/README.md`) |
| `docs/` | Block diagram, waveforms, PPA sweep and guard-bit figures |

## Simulate (VCS)

```sh
vcs -full64 -sverilog -timescale=1ns/1ps tb/ref/cordic_ref_pkg.sv rtl/*.sv tb/ref/tb_ref_ss.sv   -top tb_ref_ss   -o simv_ss   && ./simv_ss +NV=20000
vcs -full64 -sverilog -timescale=1ns/1ps tb/ref/cordic_ref_pkg.sv rtl/*.sv tb/ref/tb_ref_pipe.sv -top tb_ref_pipe -o simv_pipe && ./simv_pipe +NV=20000 +STALL=25
```

or `make TOP=tb_ref_ss` and `make TOP=tb_ref_pipe`.

Results (VCS U-2023.03): both engines 20,000 of 20,000 results equal to the reference, 0 failed; the pipeline run with 6,595 stalled clocks.

## Synthesize (Design Compiler)

```sh
dc_shell -f syn/dc/run_dc.tcl -x "set DESIGN cordic_ss; set CLK_PERIOD 2.5; set LIB_DIR <SAED32 db folder>"
dc_shell -f syn/dc/run_dc.tcl -x "set DESIGN cordic_pipe; set CLK_PERIOD 1.5; set LIB_DIR <SAED32 db folder>"
```
