# CDC design-anchor fixture

Hand-written for LintCrux on 2026-12-29. Two files, one design:

| File | Role |
|---|---|
| `aaa.sv` | `module other`: a file that is not part of the elaborated design when the top is `top2` |
| `top2.sv` | `module top2`, the top, with one `always_ff` on `clk` |
| `top2.yosys.json` | The netlist Yosys 0.70 (`read_verilog -sv`, `hierarchy -check -top top2`, `proc`, `flatten`, `write_json`) wrote for the two files; the directory prefix of each `src` was removed, so it reads as yosys-slang writes it (relative to the directory Yosys ran in) |

## Why it exists

The CDC summary and analysis notes used to cite line 1 of the first source
file. With `aaa.sv` listed first, that is a file outside the design. They cite
the declaration of the analysed top module instead.

## The expected answer, from the RTL

`module top2` is on line 1 of `top2.sv`, so `cdc/summary` and every
`cdc/analysis-note` of a run with `--top top2` cite `top2.sv`, line 1, and no
finding cites `aaa.sv`. These come from reading the RTL, not from the CDC
engine's output.
