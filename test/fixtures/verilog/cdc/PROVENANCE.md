# CDC capstone fixture

Copied from the EDU pack `cdc-soc-capstone`
(`edacrux-edu-packs/packs/`), which is the design LintCrux uses as its CDC
gate.

Four files, one design:

| File | Role |
|---|---|
| `soc_top.v` | Top; instantiates the three below and carries `clk_a` / `clk_b` |
| `producer.v` | `clk_a` domain — drives `req` and an 8-bit `data` bus |
| `consumer.v` | `clk_b` domain — samples both |
| `sync2.v` | A correct two-flop synchronizer, used on `req` only |

## Why this design and not a smaller one

It contains **both** the hazard and the correct construct. `data` crosses
`clk_a → clk_b` with nothing in between; `req` crosses through `sync2`. A
fixture with only the hazard would be passed by a detector that flags every
crossing, which is the failure mode that makes CDC tools get uninstalled. The
"`req` is NOT flagged" assertion is the half of the gate that has teeth.

## Elaboration constraints

The tests run yosys with `flatten` and deliberately **without** `opt`.

- `flatten` is required, not cosmetic: unflattened, each module is its own scope
  and a crossing *between* two instances is invisible — which is most of the
  crossings that matter.
- `opt` is omitted because it folds and retimes the exact structure the analysis
  reads. An optimized two-flop chain can be merged, at which point a correct
  design starts reporting as unsafe.

Regenerating or replacing these files means re-checking both constraints.

# Synchronizer shapes (issue #59)

| File | Role |
|---|---|
| `cdc_holes.sv` | The reproduction attached to issue #59 by its reporter, given for use as a regression test, kept byte for byte so its line numbers stay the ones the issue cites |
| `cdc_sync_negatives.sv` | Written for LintCrux next to it: the same shapes with the synchronizer in use, or the crossing on a reset or an enable, each one a hazard that stays reported |
| `cdc_holes.yosys.json`, `cdc_sync_negatives.yosys.json` | `read_verilog -sv <file>; hierarchy -check -top <top>; proc; flatten; write_json`, Yosys 0.70+post (git sha1 0c11ea098) |
| `cdc_holes.slang.json`, `cdc_sync_negatives.slang.json` | The same with `read_slang <file> --top <top>` in place of `read_verilog -sv`, Yosys 0.69+286 (git sha1 37f25dae9) with yosys-slang, OSS CAD Suite 2026-10-13 |

The pass list is the CDC engine's (`flatten`, no `opt`), so a synchronous
reset or a clock enable is a `$mux` in front of a plain `$dff`, which is the
shape the issue is about. Every `src` path in the JSON documents was cut to
the file's base name after generation; nothing else was edited.

Expected results, derived from the RTL (the destination is the line of the
`always_ff` that writes the register):

| File | Line | Register | Expected |
|---|---|---|---|
| `cdc_holes.sv` | 14 | `s0a` | protected: two-flop chain into `s0b` |
| `cdc_holes.sv` | 18 | `s1a` | protected: two-flop chain into `s1b` through `s1b`'s reset |
| `cdc_holes.sv` | 24 | `v2` | protected: `v2[0]` feeds only `v2[1]` |
| `cdc_holes.sv` | 28 | `v3` | protected: `v3[0]` feeds only `v3[1]` through the reset; one bit wide, as `a[3]` is |
| `cdc_holes.sv` | 33 | `r4` | `cdc/unsync-single-bit`: `a[4]` behind an enable and a reset, nothing after `r4` |
| `cdc_holes.sv` | 38 | `r5` | `cdc/unsync-single-bit`: `a[5]` behind an enable |
| `cdc_sync_negatives.sv` | 18 | `n0a` | `cdc/unsync-single-bit`: `n0a` also feeds `n0use` |
| `cdc_sync_negatives.sv` | 25 | `v1` | `cdc/unsync-single-bit`: `v1[0]` also feeds `q[2]` |
| `cdc_sync_negatives.sv` | 29 | `n2` | `cdc/unsync-single-bit`: `a[2]` is the synchronous reset |
| `cdc_sync_negatives.sv` | 34 | `n3` | `cdc/unsync-single-bit`: `a[3]` is the enable |

The issue's table gives line 32 for `r4`; that is the declaration, and the
register is written by the `always_ff` on line 33, as every other case is
reported at its `always_ff` line.
