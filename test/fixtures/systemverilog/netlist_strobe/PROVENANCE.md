# Netlist strobe fixture

Six designs for `netlist/strobe-from-logic` and `netlist/enable-from-logic`
(lintcrux#72), with the flattened netlist Yosys wrote for each.

| File | Role |
|---|---|
| `strobe.sv` | The example from lintcrux#72, lines 7 to 15 verbatim, inside a module header written for this fixture that declares `clk`, `run`, `a` and `b` (no licence header, so its line numbers stay fixed) |
| `fanout.sv` | Written for LintCrux on 2026-12-30: an unnamed compare that is the enable of four registers, another that is the enable of three, a flop that is the enable of eight and an input that is the enable of six |
| `hier.sv` | Written for LintCrux on 2026-12-30: a `pacer` module whose `tick` is a compare and the enable of four registers, instantiated twice; the first instance's `tick` also drives the parent's output `line_stb` |
| `gate.sv` | Written for LintCrux on 2026-12-30: logic at the point of use in one always block that updates four registers, `if (tick_ok & run)` and `if (tick_ok && run && !stall)` with `tick_ok` a flop and `run`, `stall` inputs, beside `if ((cnt == 4'd9) & run)`, a compare gated by an input, also over four registers |
| `tick.sv` | Written for LintCrux on 2027-01-01: two counters (`cnt` counts up and wraps at 9, `down` counts down and reloads 11), a register `held` loaded from an input and a register `nxt` loaded with `held + 1`, a three-state `mode` register, and seven blocks of two registers each, enabled by `cnt == 4'd4`, `run & (cnt == 4'd7)`, `down == 4'd0`, `cnt == limit`, `nxt == 4'd5`, `(cnt == 4'd2) \| run` and `(mode == 2'd1) & (cnt == 4'd6)` |
| `decode.sv` | Written for LintCrux on 2027-01-01: an enum state register whose decode `state == S_LOAD` is the enable of five 8-bit registers |
| `<design>.flat.json` | Yosys `write_json` after `proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean`, read with yosys-slang |

## Recorded

2026-12-30 on darwin-arm64 by `tool/capture_netlist_fixtures.py --fixture strobe`
(`gate` added later the same day; re-running the tool left the other three
recordings byte for byte the same; `tick` and `decode` added on 2027-01-01
the same way, and re-running the tool then left the other four recordings
byte for byte the same),
with Yosys from the OSS CAD Suite 2026-10-13, `Yosys 0.69+286 (git sha1
37f25dae9)`, yosys-slang built in: `read_slang --ignore-assertions
<design>.sv; hierarchy -check -auto-top; proc; flatten; opt_expr; opt_clean;
opt_dff; opt_clean; write_json <design>.flat.json`, run from this directory. No edit
was made to a recording.

The same passes over `read_verilog -sv` (Yosys's built-in reader) give the same
enables and drivers for `fanout.sv` (checked by hand on 2026-12-30, not
recorded).

## The expected answer, not from the tools

Read off the RTL and the issue:

- `strobe`, name mode with the default patterns: exactly one finding,
  `tick_bad`, driven by the compare on line 13 (`assign tick_bad = (cnt ==
  4'd9);`), declared on line 8. It is the enable of `b` alone: one 8-bit
  register, one cell input. `tick_ok` is a flop (line 11) and passes; the
  `tick_ok & run` on line 14 has no name and is not checked. `cnt` matches no
  pattern. Structural mode is silent at every threshold down to 2: the compare
  on line 13 is a counter tick but the enable of one register, below the two a
  counter tick needs.
- `fanout`, structural mode: the compare on line 34 is the enable of `r0` to
  `r3`, four 8-bit registers (32 flip-flops); the compare on line 41 of `s0`
  to `s2`, three. Both compare the counter `cnt` with a constant, so both are
  counter ticks: lines 34 and 41 are reported at every threshold from 2 to 8,
  and at the default. The flop `wrap_q` (line 47, eight registers) and the
  input `go` (line 58, six registers) are never reported. No signal is named
  as a strobe, so name mode is silent.
- `hier`: each instance of `pacer` has its own compare on line 12, the enable
  of its four registers. Name mode gives one finding for line 12 named
  `tick`, counting two instances (the first instance's net also carries the
  parent's `line_stb`, but the name in the driver's own module is `tick`);
  structural mode at 4 gives the same. With only `*_stb` in the list, name
  mode gives one finding named `line_stb`.

- `gate`, structural mode: each of the three blocks puts one AND net on the
  EN pins of its four registers. `tick_ok & run` (line 26) and `tick_ok &&
  run && !stall` (line 33) combine a flop and inputs, so the tick in them
  already comes from a flop: logic at the point of use, never reported, at any
  threshold. `(cnt == 4'd9) & run` (line 40) has a compare in it: reported at
  the default threshold of 4 and at every threshold down to 1, as the only
  finding. Name mode: `tick_ok` matches `tick` and is a flop, so it is silent.
  `cnt` counts, so line 40 is a counter tick and is reported at every
  threshold above 4 too; `hier`'s line 12 is one as well.

- `tick`, structural mode at the default threshold of 4: exactly three
  findings, each the enable of two registers and each a counter tick: line 30
  (a compare, `$eq`), line 35 (the compare ANDed with the input `run`, `$and`)
  and line 40 (`down == 0`, which Yosys writes as `$logic_not`). The counters
  are `cnt` and `down`, and no other register. Line 45 compares with an input,
  line 50 with a register that is loaded from another register, line 55 ORs
  the compare with an input, and line 68 ANDs it with a state decode: none of
  them is a counter tick, and at a threshold of 2 all seven blocks are
  reported, four of them as plain logic.
- `decode`, structural mode: the decode on line 20 is the enable of five
  registers (40 flip-flops) and no register counts. Reported at 4 and 5,
  silent at 6.

## Tests

- `test/services/engines/netlist/enable_rules_test.dart` and
  `enable_rules_mutation_test.dart` read the recorded netlists.
- `test/services/engines/netlist/netlist_engine_test.dart` hands `strobe`,
  `fanout` and `decode` to the engine through a stand-in Yosys.
- `test/services/engines/netlist/netlist_live_test.dart` runs the real engine
  over `strobe`, `fanout`, `gate`, `tick` and `decode` with a real Yosys with
  yosys-slang (tagged `oss-cad-live`).
