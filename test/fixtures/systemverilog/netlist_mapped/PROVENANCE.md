# Mapped-netlist fixture

Three designs for the `netlist/iob-flop` and `netlist/sync-in-srl` rules
(lintcrux#63), with the netlists Yosys wrote for each.

| File | Role |
|---|---|
| `iob_srl.sv` | The `iob_srl` module from lintcrux#63, verbatim (no licence header, so its line numbers stay the issue's) |
| `srl_mixed.sv` | Written for LintCrux on 2026-12-30: a plain 4-deep shift register and a two-flop synchronizer without `ASYNC_REG` (a crossing from `clk_a` into a three-flop chain in `clk_b`) |
| `io_prims.sv` | Written for LintCrux on 2026-12-30: pins on `IBUFDS`, `ODDR` and `STARTUPE2`, instantiated without definitions, beside one input straight into a flop and one output straight from a flop of its own |
| `<design>.flat.json` | Yosys `write_json` after `proc; flatten; opt_dff; opt_clean`, the netlist `netlist/iob-flop` reads and `netlist/sync-in-srl` reads as the design before mapping |
| `<design>.mapped.json` | The same run's `write_json` after `synth_xilinx -flatten -top <design>` (`iob_srl`, `srl_mixed`) |
| `iob_srl.slang.flat.json` | The flattened netlist of `iob_srl` again, read with yosys-slang |

## Recorded

2026-12-30 on darwin-arm64 by `tool/capture_mapped_netlist_fixtures.py`,
each Yosys run from this directory with relative file names:

- `Yosys 0.70+post (git sha1 0c11ea098)` (Homebrew), built-in reader:
  `read_verilog -sv <design>.sv; hierarchy -check -top <design>; proc;
  flatten; opt_dff; opt_clean; write_json <design>.flat.json`, then for
  `iob_srl` and `srl_mixed` `synth_xilinx -flatten -top <design>; select
  <design>; write_json -selected <design>.mapped.json` in the same run. The
  engine's own `write_json` also writes the Xilinx cell library Yosys loads
  as black boxes (14 MB here); its netlist reader keeps the top module and
  skips the rest, so the recording keeps only the top module. `io_prims` runs `hierarchy` without
  `-check`, so its primitives stay cells of their own type, as the netlist
  engine runs it while either rule is on.
- `Yosys 0.69+286 (git sha1 37f25dae9)` from the OSS CAD Suite 2026-10-13,
  yosys-slang built in: `read_slang --ignore-assertions iob_srl.sv;
  hierarchy -check -top iob_srl; proc; flatten; opt_dff; opt_clean;
  write_json iob_srl.slang.flat.json`.

The mapped netlists name the Homebrew Yosys's techmap library in the `src`
of every mapped cell, as Yosys wrote it; nothing was edited.

## The expected answer, not from the tools

From lintcrux#63's table and a reading of the RTL:

- `iob_srl`, `netlist/iob-flop`: `din` (line 5) reaches its flop `d_q`
  through the enable multiplexer; `dout` (line 6) comes from `o_q`, which
  also drives `y`; `led` (line 7) is driven by logic. The issue's table lists
  those three. By the rule the issue states (an output comes straight from a
  flop's Q), `y = o_q ^ d_q` (line 10) is driven by logic too, so it is a
  fourth finding. Not findings: `clk` and `clk_b` (clocks), `en` (drives only
  the enable), `a` (straight into `s1`), `q` (from `s3`, which drives nothing
  else).
- `iob_srl`, `netlist/sync-in-srl`: `synth_xilinx` packs the `ASYNC_REG`
  chain `s1`, `s2`, `s3` (declared on line 21) into one `SRL16E` of depth 3
  (address `0010`), the issue's case 4. The mapped netlist keeps the name
  `s3` on the SRL's output and drops `s1` and `s2`; the SRL's `src` names only
  the techmap library.
- `srl_mixed`: `m1` and `m2` are the two-flop synchronizer the CDC analysis
  recognises (`m1` is read by `m2` alone); `synth_xilinx` packs `m1`, `m2`,
  `m3` into one `SRL16E` of depth 3, a finding naming `m1` and `m2`. `sh` is
  packed into an `SRL16E` of depth 4 (address `0011`) and is not a
  synchronizer: no finding.
- `io_prims`: no `netlist/iob-flop` finding. `rx_p` and `rx_n` are on the
  `IBUFDS`, `tx`, `d_rise` and `d_fall` on the `ODDR`, `spi_clk` and `eos` on
  the `STARTUPE2`, `clk` is a clock, `usr_in` goes straight into `in_q`, and
  `usr_out` comes from `out_q`, which drives nothing else.

## Not seen in these recordings

The built-in reader's netlist has `d_q` as a `$dffe` (the enable folded in by
`opt_dff`); the yosys-slang netlist keeps it as a plain `$dff` behind a `$mux`
whose other input is `d_q` itself. The rule sees through both, and
`netlist_mapped_mutation_test.dart` checks the second with the slang
recording. No recording here has an SRL whose `src` keeps an RTL span, so the
rule's fallback match on `src` is tested on a copy of the `iob_srl` mapped
netlist edited in the test (the SRL's output net unnamed, an RTL span on the
cell), and the mutation test shows that without the name match the real
recording gives no finding.

## Tests

- `test/services/engines/netlist/iob_flop_rule_test.dart` and
  `sync_in_srl_rule_test.dart` read the recorded netlists.
- `test/services/engines/netlist/netlist_mapped_mutation_test.dart` is the
  mutation proof for both rules.
- `test/services/engines/netlist/netlist_mapped_engine_test.dart` runs the
  engine over a stand-in Yosys that hands back these netlists.
- `test/services/engines/netlist/netlist_mapped_live_test.dart` runs the real
  engine and a real Yosys over `iob_srl.sv` (tagged `oss-cad-live`).
