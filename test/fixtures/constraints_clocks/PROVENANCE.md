# Clock coverage fixtures

The designs and constraint files the constraints engine's clock checks are
tested against (issue #60). Each case is commented in its RTL; the expected
findings were written from the RTL and the constraint text before the checks
ran, and are held in the tests, never taken from the engine's output.

| File | What it is |
|---|---|
| `i60_clocks.sv`, `i60_clocks.sdc`, `xilinx_bb.v` | Cases k1 to k6 of #60, written for the checkrtl comparison: k1 a flop on an undriven clock, k2 a flop on a clock the SDC does not declare, k3 a BUFGMUX with an undeclared input, k4 a clock multiplexer in fabric, k5 a `create_clock` on a port that does not exist, k6 two flops on declared clocks (silent). `xilinx_bb.v` gives BUFGMUX its port directions as a black box. |
| `mii_clocks.sv`, `mii_clocks.xdc` | The issue's own case: four MII TX clock pins into BUFGMUXes with no clock on any of them (m1), a BUFGMUX between two declared clocks (m2), a control (m3). Read with `xilinx_bb.v`. |
| `more_clocks.sv`, `xilinx_clock_bb.v` | Two clocks combined in logic (n1), a divided clock (n2), an MMCM output through a BUFG (n3), a control (n4). The constraint texts are in the tests. |
| `gated_clocks.sv` | Clocks gated in logic: an AND gate whose enable a multiplexer selects (g1), the same enable as an if/else (g2), a gate written as a multiplexer with a constant (g3), all silent with `clk_a` declared; and a multiplexer in logic between `clk_a` and a register-divided clock (g4). Read with no black boxes. |
| `mmcm_clocks.sv`, `xilinx_mmcm_bb.v` | Two MMCM outputs inside a clocking wizard, named as Vivado's IP names them (`clk_out1_clk_wiz_0`, `clk_out2_clk_wiz_0`), into a BUFGMUX (p1), and one of them and `clk_b` into another (p2). The constraint texts, relating the derived clocks by their Vivado names, by MMCM pin and with `-include_generated_clocks`, are in the tests. |
| `*.flat.json` | The flattened netlist of each design as the constraints engine elaborates it for the clock checks, recorded with Yosys 0.70 run in this directory (so `src` names bare files): `read_verilog <black boxes>; read_verilog -sv <design>; hierarchy -check -top <top>; proc; flatten; write_json <top>.flat.json` (no `read_verilog <black boxes>` for `gated_clocks`). |

`../checkrtl/i60_clocks_sdc.json` is the checkrtl plugin's report for
`i60_clocks.sv` with `-sdc i60_clocks.sdc`, recorded in this directory with
the plugin and the Yosys it was built for, as the checkrtl engine runs it
(`checkrtl_models; checkrtl -rule clocks -all -max-violations 0 -sdc
i60_clocks.sdc -json ...`).

To re-record a netlist after changing a design, run the Yosys script above in
this directory and update the expectations by hand from the RTL.
