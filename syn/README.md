# Synthesis

| File | What it is |
|---|---|
| `cordic_ss.sdc`, `cordic_ss_mcp.sdc`, `cordic_pipe.sdc` | Constraints: clock, input and output delays, and the output-stage multicycle path (`_mcp`) |
| `dc/run_dc.tcl` | Design Compiler: synthesis, reports (area, timing, power, QoR), netlist, SDF and SDC |
| `fc/run_fc.tcl` | Fusion Compiler |
| `gls_vcs.sh`, `tb_power.sv` | Gate-level simulation in VCS with SDF delays: the netlist next to its RTL, every result must match |
| `sta.tcl` | OpenSTA timing script |
| `results/` | PPA results of the open-source flow (Yosys 0.70 and OpenSTA, NanGate 45 nm, pre-layout) |

## Design Compiler

```sh
dc_shell -f syn/dc/run_dc.tcl -x "set DESIGN cordic_pipe; set CLK_PERIOD 1.5; set LIB_DIR <SAED32 db folder>"
```

`DESIGN` is `cordic_pipe`, `cordic_ss` or `cordic_ss_mcp`. Reports, netlist, SDF and SDC go to `syn/dc/out_<DESIGN>/`.

## Gate-level simulation

```sh
CELLS=<SAED32 cell models .v> syn/gls_vcs.sh syn/dc/out_cordic_pipe/cordic_pipe_netlist.v \
    syn/dc/out_cordic_pipe/cordic_pipe.sdf cordic_pipe 1600
```

Give a clock period (ps) above the netlist's fastest clock.
