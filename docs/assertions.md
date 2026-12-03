# Assertions, coverage and mutation proof

Owner: Wissal. Adds the verification pieces the repo did not have: SystemVerilog assertions (SVA),
functional coverage (covergroups), a code coverage flow, and a mutation test that proves the
assertions detect real bugs. Nothing in `rtl/` or the existing testbenches is changed: every file
is bound into the design with `bind`, so every existing test checks the assertions for free.

| File | What it is |
|---|---|
| `tb/sva/control_sva.sv` | 22 assertions on the FSM: state transitions, counter, mode latching, direction rule, one-hot style output equations |
| `tb/sva/cordic_ss_sva.sv` | 14 assertions on the iterative engine: reset, handshake, exact latency, ovf rules, lanes hold, zero vector, convergence of z or y at out_valid |
| `tb/sva/cordic_pipe_sva.sv` | 8 assertions plus a tag queue check on the pipeline: reset, stall hold, exact latency, tag queue (no drop, no invent, in order), buffer depth, skid flag |
| `tb/cov/cordic_cov.sv` | covergroups for both engines (needs VCS to run, see below) |
| `scripts/run_sva.py` | runs the regression groups with the assertions bound in (Verilator or VCS, optional code coverage) |
| `scripts/mutate_sva.py` | injects 24 deliberate bugs into a copy of `rtl/` and records which check catches each |

## How to run

    python3 scripts/run_sva.py                  # Verilator, every group that has an engine in it
    python3 scripts/run_sva.py --only D,J       # some groups
    python3 scripts/run_sva.py --sim vcs --cov  # VCS lab machines: assertions + code coverage + urg report
    python3 scripts/mutate_sva.py               # the mutation test (about 20 minutes)

A group fails if its testbench fails or any assertion fires. An assertion failure prints
`<module>: <rule that broke>` with the simulation time.

## What the assertions say (short version)

**FSM (`control_sva`)**: ready is exactly IDLE or DONE; out_valid is exactly DONE; init is a start
taken while ready; the lane enable is EXE or a taken start; sigma follows the rule (rotation: not z
sign, vectoring: y sign); the counter starts at 0 (circular) or 1 (linear), steps by 1, and EXE ends
right after i = ITER - 1; linear never runs i = 0; the mode registers load only on a taken start.

**Iterative engine (`cordic_ss_sva`)**: after reset the engine is idle; out_valid lasts one clock;
the result comes exactly N + 1 clocks (circular) or N clocks (linear) after the start, plus one with
OUT_WAIT, and never without such a start; ovf is set at the start for a divide with abs(y) >= abs(x),
computed with plain integer math in the assertion, and it stays set until the next start; the lanes
hold when the enable is low; a zero vector returns z_in unchanged; no X on a valid result; when
out_valid rises, the residual is small (circular rotation: z near 0, vectoring: y near 0). The last
one catches a datapath that runs but does not converge, without needing any reference model.

**Pipeline (`cordic_pipe_sva`)**: after reset nothing is valid and the input is ready; while the
consumer stalls, the result and its tag hold; a result never leaves earlier than popcount(CUTS) + 1
clocks after its operation, and with no stall it leaves exactly then; a queue of tags checks that
nothing is dropped, invented or reordered; at most LAT + 2 operations are in flight; in_ready is the
inverse of the skid flag.

## Results

**Regression with assertions bound in (Verilator): 14 groups, 0 assertion failures.**
Groups C, U7, D, E, F, G, H, I, J, J0, J18, M, X, S (output stage, datapath, control, rotation,
vectoring, linear, overflow, data types, pipeline at 3 depths, python model, examples, first tb).
The cover properties are reached: in `tb_control` the FSM covers hit (back to back 39, start
ignored while busy 698, start in HOLD 1, reset in the middle of a run 1); in `tb_pipeline` the pipe covers
hit thousands of times (stall 17,938, skid in use 14,051, back to back 81,568, bubbles 17,366, skid full with new input 10,624).

**Mutation test: 24 injected bugs.** The existing testbenches alone caught 23 of 24. With the
assertions bound in, 24 of 24 were caught by at least one of them. The assertions alone caught 23 of 24.

- One bug only the assertions caught: the lane enable stuck high in IDLE (no result is wrong, so no
  testbench notices, but the lanes are toggling for nothing, and that is wasted power).
- One bug only the testbenches caught is a value accuracy bug (gain constant with 4 digits). Assertions
  are about behaviour and protocol; the scoreboard and the Python model are what check numbers.
- For the pipeline the testbench already catches everything, but the assertions name the broken
  rule (for example "result after only 5 clocks, minimum is 21"), which is much faster to debug.

| Injected bug | Existing testbenches alone | With assertions | First assertion that fired |
|---|---|---|---|
| ready low in the out_valid clock (no back to back) | caught (control) | caught (control,rotation,vectoring,linear) | cordic_ss: ready must be high with out_valid |
| EXE ends one iteration early | caught (control,rotation,linear) | caught (control,rotation,vectoring,linear) | cordic_ss: out_valid without a start of the right age |
| vectoring direction inverted | caught (control,vectoring,linear) | caught (control,vectoring,linear) | control: wrong sigma rule in EXE |
| rotation direction inverted | caught (control,rotation,linear) | caught (control,rotation,linear) | control: wrong sigma rule in EXE |
| a start during EXE restarts the counter | caught (control) | caught (control) | control: counter must step by 1 in EXE |
| gain correction also applied in linear mode | caught (control,linear) | caught (control,linear) | control: scale_en must be 1 only in DONE and circular |
| mode_cl read live, not latched at start | caught (control) | caught (control) | control: mode registers changed without a start |
| lane enable stuck high in IDLE | MISSED | caught (control,rotation,vectoring,linear) | control: lane enable must be EXE or a start taken |
| linear mode starts at i = 0 (first start only) | caught (control) | caught (control,linear) | control: counter must start at 0 (circular) or 1 (linear) |
| ovf not cleared by the next start | caught (rotation,linear) | caught (control,rotation,linear) | cordic_ss: divide range flag wrong at start |
| ovf drops after one clock | caught (linear) | caught (control,rotation,linear) | cordic_ss: ovf must hold until the next start |
| divide range off by one (abs(y) = abs(x) not flagged) | caught (linear) | caught (linear) | cordic_ss: divide range flag wrong at start |
| angle table always entry 0 | caught (control,rotation,vectoring) | caught (control,rotation) | cordic_ss: circular rotation did not drive z to zero |
| x shifter never shifts | caught (control,rotation,vectoring,linear) | caught (control,vectoring,linear) | cordic_ss: vectoring did not drive y to zero |
| 180 degree fold removed | caught (control,rotation,vectoring) | caught (control,rotation,vectoring) | cordic_ss: vectoring did not drive y to zero |
| zero vector hold removed | caught | caught | cordic_ss: zero vector must return z_in unchanged |
| gain constant K with 4 digits (small error) | caught (rotation,vectoring) | missed |  |
| ranks keep moving while the consumer stalls | caught (pipeline) | caught (pipeline) | cordic_pipe: in_ready must be the inverse of the skid flag |
| in_ready stuck high | caught (pipeline) | caught (pipeline) | cordic_pipe: in_ready must be the inverse of the skid flag |
| skid entry never refills the output | caught (pipeline) | caught (pipeline) | cordic_pipe: tag 43 out of order, expected 42 (dropped or reordered) |
| result dropped when stalled | caught (pipeline) | caught (pipeline) | cordic_pipe: result or tag changed (or dropped) while the consumer stalled |
| tag lost in the output stage | caught (pipeline) | caught (pipeline) | cordic_pipe: tag 0 out of order, expected 1 (dropped or reordered) |
| valid bypasses the rank registers (arrives early) | caught (pipeline) | caught (pipeline) | cordic_pipe: result after only 5 clocks, minimum is 21 |
| in flight result not parked in the skid entry | caught (pipeline) | caught (pipeline) | cordic_pipe: tag 0 out of order, expected 42 (dropped or reordered) |

## Honest limits

- **Covergroups were checked for syntax and meaning only (slang, zero errors), not run.** Verilator does not
  execute covergroups and the lab VCS is not available here. Run them on the lab machines and look at the report.
  The flag for collecting covergroups in VCS, as far as I know, is `-cm line+cond+fsm+tgl+branch+assert` plus
  `-cm_name`, with the functional coverage included in the same database when the covergroups are compiled in.
  I did not confirm that in a run, so if `urg` shows no group coverage, check the VCS user guide for the
  covergroup option first.
- Groups K (motor control) and O (OOP testbench) do not build or fail in Verilator 5.020 and 5.034 even
  without any of these files (the same on the repo as pushed), so they could not be run with assertions here.
  They should be run on VCS: `python3 scripts/run_sva.py --sim vcs --only K,K4,O`.
- Group T (`temp_tb`) drives `start` with a nonblocking assignment on the clock edge. Verilator samples that
  value after the edge, so it reports a false assertion failure. VCS samples in the preponed region and is fine.
  Not in the default list for that reason.
- The convergence assertions use tolerances (a few LSB per iteration). They passed everywhere here, but if a
  new data type fails them by one or two LSB, loosen the tolerance before suspecting the RTL.
