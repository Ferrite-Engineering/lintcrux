# Mapped-netlist fixture

Five designs for the `netlist/iob-flop` and `netlist/sync-in-srl` rules
(lintcrux#63), with the netlists Yosys wrote for each.

| File | Role |
|---|---|
| `iob_srl.sv` | The `iob_srl` module from lintcrux#63, verbatim (no licence header, so its line numbers stay the issue's) |
| `srl_mixed.sv` | Written for LintCrux on 2026-12-30: a plain 4-deep shift register (its input `d` also feeds a flop of its own, so it is not a synchronizer input) and a two-flop synchronizer without `ASYNC_REG` (a crossing from `clk_a` into a three-flop chain in `clk_b`) |
| `srl_port.sv` | Written for LintCrux on 2026-12-30: an `ASYNC_REG` synchronizer `s1`, `s2` whose third flop is the output port `q` itself |
| `io_prims.sv` | Written for LintCrux on 2026-12-30: pins on `IBUFDS`, `ODDR` and `STARTUPE2`, instantiated without definitions, beside one input straight into a flop and one output straight from a flop of its own |
| `fd_prims.sv` | Written for LintCrux on 2026-12-30: Xilinx `FDRE` and `FDCE` instantiated by hand, without definitions, at inputs and outputs |
| `<design>.flat.json` | Yosys `write_json` after `proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean`, the netlist `netlist/iob-flop` reads and `netlist/sync-in-srl` reads as the design before mapping |
| `<design>.mapped.json` | The same run's `write_json` after `synth_xilinx -flatten -top <design>` (`iob_srl`, `srl_mixed`, `srl_port`) |
| `iob_srl.slang.mux.json` | `iob_srl` read with yosys-slang and flattened with `opt_dff; opt_clean` only (no `opt_expr`), so the enable stays a `$mux` in front of a plain flop; the engine's passes fold it into the flop |
| `iob_srl.slang.flat.json` | The flattened netlist of `iob_srl` again, read with yosys-slang |

## Recorded

2026-12-30 on darwin-arm64 by `tool/capture_mapped_netlist_fixtures.py`,
each Yosys run from this directory with relative file names:

- `Yosys 0.70+post (git sha1 0c11ea098)` (Homebrew), built-in reader:
  `read_verilog -sv <design>.sv; hierarchy -check -top <design>; proc;
  flatten; opt_expr; opt_clean; opt_dff; opt_clean; write_json <design>.flat.json`, then for
  `iob_srl`, `srl_mixed` and `srl_port` `synth_xilinx -flatten -top
  <design>; select <design>; write_json -selected <design>.mapped.json` in
  the same run. The engine's own `write_json` also writes the Xilinx cell
  library Yosys loads as black boxes (14 MB here); its netlist reader keeps
  the top module and skips the rest, so the recording keeps only the top
  module. `io_prims` and `fd_prims` run `hierarchy` without `-check`, so
  their primitives stay cells of their own type, as the netlist engine runs
  it while either rule is on. `srl_port` and `fd_prims` were recorded later
  the same day with `--design`.
- `Yosys 0.69+286 (git sha1 37f25dae9)` from the OSS CAD Suite 2026-10-13,
  yosys-slang built in: `read_slang --ignore-assertions iob_srl.sv;
  hierarchy -check -top iob_srl; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean;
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
- `srl_port`, `netlist/sync-in-srl`: `synth_xilinx` packs `s1`, `s2` and the
  output flop `q` into one `SRL16E` of depth 3 (address `0010`): one finding
  naming `s1` and `s2` (declared on line 7). The SRL's output bit carries no
  declared name (`iopadmap` puts the port `q` on the `OBUF`'s output), its
  `src` names only the techmap library, and its data input is the `IBUF` of
  the port `a`: the rule ties it back by that input.
- `fd_prims`, `netlist/iob-flop`: `din` goes straight into an `FDRE` whose
  `CE` is tied to 1 and `R` to 0, and `dout` comes from an `FDCE` that drives
  nothing else: neither is a finding. `din_en` (line 6) reaches an `FDRE`
  whose `CE` is `en` (through the enable), `dshared` (line 8) comes from an
  `FDRE` whose Q also drives `nshared`, and `nshared` (line 9) is driven by
  logic. `clk` is a clock; `en` and `rst` drive only `CE` and `CLR`.
- `io_prims`: no `netlist/iob-flop` finding. `rx_p` and `rx_n` are on the
  `IBUFDS`, `tx`, `d_rise` and `d_fall` on the `ODDR`, `spi_clk` and `eos` on
  the `STARTUPE2`, `clk` is a clock, `usr_in` goes straight into `in_q`, and
  `usr_out` comes from `out_q`, which drives nothing else.

## Not seen in these recordings

The built-in reader's netlist has `d_q` as a `$dffe` (the enable folded in by
`opt_dff`), and so is the engine's yosys-slang netlist. Without `opt_expr`
the yosys-slang netlist keeps it as a plain `$dff` behind a `$mux` whose other
input is `d_q` itself (`iob_srl.slang.mux.json`). The rule sees through both,
and `netlist_mapped_mutation_test.dart` checks the second. No recording here has an SRL whose `src` keeps an RTL span, so the
rule's fallback match on `src` is tested on a copy of the `iob_srl` mapped
netlist edited in the test (the SRL's output net and the input port `a`
unnamed, an RTL span on the cell). The case where no name ties an SRL back
at all is tested on a copy of the `srl_port` mapped netlist with the port
`a` unnamed.

## Tests

- `test/services/engines/netlist/iob_flop_rule_test.dart` and
  `sync_in_srl_rule_test.dart` read the recorded netlists.
- `test/services/engines/netlist/netlist_mapped_mutation_test.dart` is the
  mutation proof for both rules.
- `test/services/engines/netlist/netlist_mapped_engine_test.dart` runs the
  engine over a stand-in Yosys that hands back these netlists.
- `test/services/engines/netlist/netlist_mapped_live_test.dart` runs the real
  engine and a real Yosys over `iob_srl.sv`, `srl_port.sv`, `fd_prims.sv` and
  `io_prims.sv` (tagged `oss-cad-live`), with yosys-slang when the Yosys has
  it: yosys-slang refuses an unknown module, so the engine reads the Xilinx
  black boxes first, and `io_prims` and `fd_prims` come out as in the
  recordings above (checked on the OSS CAD Suite's Yosys 0.69). `buf_prims.sv`
  (`IBUF` and `OBUF` with an `IOSTANDARD` parameter, and `BUFG`) gives no
  `netlist/iob-flop` finding: every pad pin is wired to an I/O primitive.
- `cells_xtra_modules.txt` is the module list of Yosys 0.69's
  `techlibs/xilinx/cells_xtra.v` (OSS CAD Suite 2026-10-13, `grep '^module '`).
  `iob_flop_rule_test.dart` checks every `IoPrimitives.xilinx` and
  `FlopPrimitives.xilinx` name is in it or in the engine's own declarations;
  `IBUF`, `IBUFG`, `OBUF`, `OBUFT`, `IOBUF`, `BUFG`, `BUFGCTRL` and `BUFHCE`
  are not in it (Yosys ships them in `cells_sim.v`).
