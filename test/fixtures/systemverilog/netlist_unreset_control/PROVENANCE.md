# Netlist unreset-control fixture

Designs for the `netlist/unreset-control` rule (lintcrux#58): a flop with no
reset whose value reaches a control input, and the qualified case where a
flop with a reset masks that control input out of reset. Beside each design,
the netlist Yosys wrote for it.

| File | Role |
|---|---|
| `stall.sv` | The example in lintcrux#58's description, wrapped in a module: lines 4 and 5 are the issue's two lines verbatim, `rdy` is an input |
| `t.sv` | The module `t` from a comment on lintcrux#58, verbatim (no licence header, so its line numbers stay the comment's) |
| `t_sync.sv` | `t` with the synchronous reset the comment's note (1) names (`always_ff @(posedge clk)`) |
| `t_unmasked.sv` | `t` without the `~vld` term in `load`, the case the maintainer's reply on lintcrux#58 says must be reported |
| `noreset_ctrl.sv` | Written for LintCrux on 2026-12-30: four cases of the shapes lintcrux#58 describes, c1 to c4 |
| `sync_clear.sv` | Written for LintCrux on 2026-12-30: a synchronous clear driven by a reset-named net and by one that is not, and a register with a declaration initializer as a memory's write enable |
| `<design>.flat.json` | Yosys `write_json` after `proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean`, read with yosys-slang |

## Recorded

2026-12-30 on darwin-arm64 by `tool/capture_netlist_fixtures.py --fixture
unreset-control`, with Yosys from the OSS CAD Suite 2026-10-13, `Yosys
0.69+286 (git sha1 37f25dae9)`, yosys-slang built in:
`read_slang --ignore-assertions <design>.sv; hierarchy -check -auto-top;
proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; write_json <design>.flat.json`,
run from this directory. Nothing in a recording is edited.

## The expected answer, not from the tools

`test/services/engines/netlist/unreset_control_expected.dart` holds it; the
reasons:

- `stall`: `vld` is reported. It has no reset and reaches its own enable
  through `stall` (the issue).
- `t`: nothing is reported. `vld` resets to 0, so `~vld` makes `load` equal
  to `d_vld` from reset on, whatever `data` holds; `data` is masked (the
  comment and the maintainer's reply on lintcrux#58).
- `t_sync`: nothing is reported, for the same reason; `vld`'s synchronous
  reset is driven by `rst`, a reset-named net, so it is a reset.
- `t_unmasked`: `data` is reported. Without `~vld`, `load` depends on
  `data[0]` whatever `vld` holds, and `load` is `data`'s own enable.
- `noreset_ctrl`: `vld` (c1, its own enable through `stall`), `mode` (c2,
  which selects the next value of the reset counter `cnt`) and `clr` (c3,
  the synchronous clear of the reset register `acc`) are reported; the data
  pipeline `p1`, `pipe` (c4) is not.
- `sync_clear`: `go_c` (cleared by `clr`, not a reset name, and the select of
  a multiplexer) and `init_q` (a declaration initializer is not a reset; it
  is a memory's write enable) are reported. `go_r`, cleared by `rst`, is not.

The rule that a synchronous clear is a reset only when a reset-named net
drives it is a decision recorded for review, not something Yosys says; the
`sync_clear` answers follow from it.

## Tests

- `test/services/engines/netlist/unreset_control_rule_test.dart` and
  `unreset_control_mutation_test.dart` read the recorded netlists.
- `test/services/engines/netlist/netlist_engine_test.dart` runs the engine
  over a stand-in Yosys that hands back the recordings.
- `test/services/engines/netlist/unreset_control_merge_test.dart` merges the
  findings with checkrtl's `xctrl`.
- `test/services/engines/netlist/netlist_live_test.dart` runs the real engine
  over a real Yosys with yosys-slang on every design (tagged `oss-cad-live`).
