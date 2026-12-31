# Netlist initial-value fixture

Two designs for the `netlist/initial-value` rule and its merge with
Verilator's `PROCASSINIT` (lintcrux#71), with what Yosys and Verilator wrote
for each.

| File | Role |
|---|---|
| `plant.sv` | The `plant` module from lintcrux#71, verbatim (no licence header, so its line numbers stay the issue's) |
| `rom.hex` | The 16-entry image `plant.sv`'s `$readmemh` loads; written for this fixture. yosys-slang stops when the file is missing |
| `nested.sv` | Written for LintCrux on 2026-12-30: a parameterized `leaf` instantiated three times (twice at `W = 4`, once at `W = 8`) and a `once` module instantiated once, each with an initialized register |
| `<design>.proc.json` | Yosys `write_json` straight after `proc`, read with yosys-slang |
| `<design>.verilator.txt` | Verilator `--lint-only -Wall` stderr |
| `<design>.verilator.sarif` | The same Verilator run's `--diagnostics-sarif-output` |

## Recorded

2026-12-30 on darwin-arm64 by `tool/capture_netlist_fixtures.py`:

- Yosys from the OSS CAD Suite 2026-10-13, `Yosys 0.69+286 (git sha1
  37f25dae9)`, yosys-slang built in:
  `read_slang --ignore-assertions <design>.sv; hierarchy -check -auto-top;
  proc; write_json <design>.proc.json`, run from this directory.
- Verilator 5.052 2026-09-05 (Homebrew): `verilator --lint-only -Wall
  -Wno-fatal --diagnostics-sarif-output <design>.verilator.sarif
  <design>.sv`, run from this directory.

The one edit made to a recording: Verilator writes each SARIF artifact URI as
`file://` plus this directory's absolute path even for a relative argument;
the tool rewrites that prefix to the relative `file:` form, so the file names
no machine.

## The expected answer, not from the tools

- `plant`: exactly three findings, as lintcrux#71 lists them: `q` (line 2, an
  output port, `= 1'b0`), `cnt` (line 3, `= '0`) and `flag` (line 4, set by
  `initial flag = 1'b1` on line 9). Not findings: the ROM contents (`rom`
  loaded by `$readmemh`, `rom2`'s array initializer), the net declaration
  assignment `w`, and the automatic locals `t` and `u`.
- `plant` and Verilator: `PROCASSINIT` fires where a process assigns a
  variable declared with a value, so on `q` and `cnt`; it does not see a
  value set in an `initial` block, so not on `flag` (the issue's table says
  so). With both engines the run shows three findings, `q` and `cnt` naming
  Verilator too.
- `nested`: yosys-slang flattens while it reads, so each instance's register
  is its own wire in `top`: `u_a.acc`, `u_b.acc`, `u_c.acc` (all declared on
  line 2) and `u_once.s` (line 8), four findings. Verilator reports
  `PROCASSINIT` once per declaration, naming one instance: `acc` in
  `top.u_c` and `s` in `top.u_once`, which merge with those two.

## What Yosys 0.69 was not seen to write

The rule drops a wire whose `init` has no defined bit (all `x`) and a wire
Yosys named itself (a `$` name or `hide_name: 1`, such as a `$func$` local
the built-in reader lowers). Neither input was seen from the Yosys above:
`plant`'s automatic locals leave no `init` wire with either frontend, and an
`= 'x` initializer is dropped before `write_json`. Both filters are defensive.
`initial_value_mutation_test.dart` exercises them with scans written by hand,
not with recordings.

## Tests

- `test/services/engines/netlist/initial_value_rule_test.dart` and
  `initial_value_mutation_test.dart` read the recorded netlists.
- `test/services/engines/netlist/procassinit_merge_test.dart` and
  `procassinit_cache_test.dart` read the recorded Verilator output beside
  them.
- `test/services/engines/netlist/netlist_live_test.dart` runs the real engine
  over a real Yosys with yosys-slang (tagged `oss-cad-live`).
