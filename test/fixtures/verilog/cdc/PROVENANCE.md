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

# Pins, mixed-domain logic, synchronizer intent, reconvergence (issue #62)

| File | Role |
|---|---|
| `cdc_pins.sv` | Written for LintCrux: a crossing into each flop pin (D, the enable, the synchronous reset), logic mixing clock domains before a flop, an inverter before a synchronizer, and synchronizers with and without `ASYNC_REG` |
| `cdc_reconv_bus.sv` | Written for LintCrux: a binary and a Gray counter each synchronized bit by bit and compared, two flags synchronized separately and combined, and one flag synchronized twice |
| `cdc_pins.yosys.json`, `cdc_reconv_bus.yosys.json` | `read_verilog -sv <file>; hierarchy -check -top <top>; proc; flatten; write_json`, Yosys 0.70+post (git sha1 0c11ea098) |
| `cdc_pins.slang.json`, `cdc_reconv_bus.slang.json` | The same with `read_slang <file> --top <top>` in place of `read_verilog -sv`, Yosys 0.69+286 (git sha1 37f25dae9) with yosys-slang, OSS CAD Suite 2026-10-13 |

Every path in the JSON documents (the `src` attributes and the generated
names that carry a file) was cut to the file's base name after generation;
nothing else was edited.

Expected results, derived from the RTL and written before the engine handled
these cases (the line is the `always_ff` that writes the flop):

| File | Case | Line | Flop | Expected |
|---|---|---|---|---|
| `cdc_pins.sv` | p1 | 23 | `r1` | `cdc/unsync-single-bit`: `a` into D, used by logic |
| `cdc_pins.sv` | p2 | 27 | `r2` | `cdc/unsync-single-bit`: `a` into the enable of a flop with an asynchronous reset |
| `cdc_pins.sv` | p3 | 32 | `r3` | `cdc/unsync-single-bit`: `a` into the synchronous reset of a flop with an enable of its own clock |
| `cdc_pins.sv` | p4 | 37 | `r4` | `cdc/mixed-domain-logic`: logic mixes `clk_a` and `clk_c` before a `clk_b` flop; one finding naming both sources |
| `cdc_pins.sv` | p5 | 41 | `r5` | `cdc/mixed-domain-logic`: logic mixes `clk_a` with the flop's own `clk_b` |
| `cdc_pins.sv` | p6 | 45 | `r6` | `cdc/logic-before-sync`: an inverter before a two-flop chain; a warning, an error in strict mode |
| `cdc_pins.sv` | p7 | 49 | `s7a` | silent: a two-flop synchronizer, both stages `ASYNC_REG` |
| `cdc_pins.sv` | p8 | 53 | `s8a` | silent; in strict mode `cdc/missing-async-reg` naming `s8a` and `s8b` |
| `cdc_pins.sv` | p9 | 57 | `s9` | `cdc/unsync-single-bit`: one `ASYNC_REG` flop whose output goes into logic is not a synchronizer |
| `cdc_reconv_bus.sv` | b1 | 24 | `b1m` | `cdc/per-bit-sync-bus`: a binary counter synchronized bit by bit |
| `cdc_reconv_bus.sv` | b2 | 29 | `b2m` | silent: a Gray counter synchronized bit by bit |
| `cdc_reconv_bus.sv` | r1 | 35 | `q[2]` | `cdc/reconvergence`: `x_a` and `y_a` synchronized separately (line 34) and combined |
| `cdc_reconv_bus.sv` | d1 | 39 | `xm2` | silent: `x_a` synchronized a second time, never combined with the first copy; not a rule of the cdc engine |

# Asynchronous set, reset and clear driven by logic (issue #61)

| File | Role |
|---|---|
| `arst_combo.sv` | The reproduction attached to issue #61 by its reporter, kept byte for byte so its line numbers stay the ones the issue cites |
| `arst_extra.sv` | Written for LintCrux next to it: a clear from one flop and a port (a reset synchronizer with a test bypass), a set from two flops, and a reset through an inverter of the synchronizer |
| `arst_extra_held.sdc` | `set_case_analysis 0` on `test_mode`: the same design in test mode |
| `arst_combo.yosys.json`, `arst_extra.yosys.json` | `read_verilog -sv <file>; hierarchy -check -top <top>; proc; flatten; write_json`, Yosys 0.70+post (git sha1 0c11ea098) |
| `arst_combo.slang.json`, `arst_extra.slang.json` | The same with `read_slang <file> --top <top>` in place of `read_verilog -sv`, Yosys 0.72+19 (git sha1 d7ebcc3a7) with yosys-slang, OSS CAD Suite 2026-12-16 |

Every path in the JSON documents was cut to the file's base name after
generation; nothing else was edited. The built-in reader folds the inverter
of `assign clr1_n = ~(fa & fb)` into the reset's polarity, so its `$adff`
reads the AND and `clr1_n` is the inverter's output; yosys-slang writes each
flop as an `$aldff` whose `ALOAD` is the net the RTL names.

Expected results, derived from the RTL (the line is the `always_ff` that
writes the flop); the rule is `cdc/async-reset-from-logic`:

| File | Case | Line | Flop | Expected |
|---|---|---|---|---|
| `arst_combo.sv` | 0 | 20 | `q[0]` | silent: cleared by the synchronizer's flop |
| `arst_combo.sv` | 1 | 26 | `q[1]` | reported: cleared by `clr1_n`, logic of `fa` and `fb` |
| `arst_combo.sv` | 2 | 32 | `q[2]` | reported: cleared by `clr2_n`, logic of the synchronizer (`rs[1]`) and `fa` |
| `arst_extra.sv` | 3 | 24 | `q[0]` | reported: cleared by `clr3_n`, logic of the synchronizer and the port `test_mode`; silent with `test_mode` held at 0 or 1 |
| `arst_extra.sv` | 4 | 30 | `q[1]` | reported: set by `set4`, logic of `fa` and `fb` |
| `arst_extra.sv` | 5 | 36 | `q[2]` | silent: reset through an inverter of the synchronizer |

# Asynchronous top-level inputs (issue #66)

| File | Role |
|---|---|
| `cdc_async_input.sv` | Written for LintCrux: one clock and three serial inputs that are not synchronous to it, each reaching a two-flop synchronizer (through a loopback multiplexer, through an inverter, straight in), and an input sampled by one flop in use |
| `cdc_sync_inputs.sv` | Written for LintCrux: one clock and inputs that are all synchronous to it (a synchronous reset, an enable, a data bus into an accumulator, the enable registered once into an output) |
| `cdc_async_input.yosys.json`, `cdc_sync_inputs.yosys.json` | `read_verilog -sv <file>; hierarchy -check -top <top>; proc; flatten; write_json`, Yosys 0.69+286 (git sha1 37f25dae9), OSS CAD Suite 2026-10-13 |
| `cdc_async_input.slang.json`, `cdc_sync_inputs.slang.json` | The same with `read_slang <file> --top <top>` in place of `read_verilog -sv`, the same Yosys with yosys-slang |

Every path in the JSON documents (the `src` attributes and the generated
names that carry a file) was cut to the file's base name after generation;
nothing else was edited.

Expected results, derived from the RTL and written before the engine handled
top-level inputs (the line is the `always_ff` that writes the flop):

| File | Case | Line | Flop | Expected |
|---|---|---|---|---|
| `cdc_async_input.sv` | u1 | 20 | `u1a` | `rx` reaches only the first stage of a synchronizer, so it is asynchronous (inferred); `cdc/mixed-domain-logic`: the loopback multiplexer mixes `async:rx` with `clk` |
| `cdc_async_input.sv` | u2 | 24 | `u2a` | `rx2` inferred; `cdc/logic-before-sync`, a lone inverter: a warning, an error in strict mode |
| `cdc_async_input.sv` | u3 | 28 | `u3a` | `rx3` inferred; silent, a protected crossing; in strict mode `cdc/missing-async-reg` naming `u3a` and `u3b`. With an XDC `set_input_delay -clock clk ... [get_ports rx3]`, synchronous and no crossing |
| `cdc_async_input.sv` | l | 14 | `lb_q` | `loopback` is sampled by one flop in use: treated as synchronous |
| `cdc_async_input.sv` | summary | | | 1 clock domain, 3 crossings, 2 unsafe; inputs 3 asynchronous (inferred), 1 synchronous |
| `cdc_sync_inputs.sv` | s1 | | | clean, 0 crossings; the summary in its 2.0 words and the `only 1 clock domain(s) found` note; `rst`, `en` and `din` synchronous |
| `cdc_sync_inputs.sv` | s1x | | | with an XDC `set_input_delay -clock clk ... [all_inputs]` (added after review): clean, the summary still in its 2.0 words; the three inputs synchronous by constraint |
| `cdc_sync_inputs.sv` | s2 | 12, 15 | `acc`, `valid_q` | with `en` declared asynchronous: `cdc/unsync-single-bit` at both (the enable of `acc`, the data input of `valid_q`) |

# Crossings captured inside an instance (issue #67)

| File | Role |
|---|---|
| `cdc_instances.v` | Written for LintCrux: a two-flop synchronizer module `sync2` and a parameterised one `syncw`, and three tops that each send a clk_a register through an AND gate into an instance of one of them in clk_b, so the register that captures the crossing is `s1` of the instantiated module |
| `cdc_instances.inst_once.yosys.json`, `cdc_instances.inst_twice.yosys.json`, `cdc_instances.inst_param.yosys.json` | `read_verilog cdc_instances.v; hierarchy -check -top <top>; proc; flatten; write_json`, run in this directory, Yosys 0.72+19 (git sha1 d7ebcc3a7), OSS CAD Suite 2026-12-16 |

The files name sources by their base name because Yosys ran in this
directory; nothing was edited. `flatten` leaves one `$scopeinfo` cell per
instance, whose `module` attribute names the module (`sync2`, or for
`syncw` with `W` set to 2 the copy
`$paramod\syncw\W=s32'00000000000000000000000000000010`).

Expected results, derived from the RTL. Each crossing is `cdc/logic-before-sync`
(an AND gate before the first stage), at the block of `sync2` or `syncw`
that writes `s1`, and its `merge_key` names the register by the module
that declares it, as the checkrtl plugin names it in its JSON:

| Top | Crossings | Into | `merge_key` |
|---|---|---|---|
| `inst_once` | 1, from `fa` | `u_go1.s1` | `crossing/reg:sync2.s1` |
| `inst_twice` | 2, from `fa` and `fb` | `u_x.s1`, `u_y.s1` | `crossing/reg:sync2.s1` on both |
| `inst_param` | 2, from `fa` and `fb` | bits 0 and 1 of `u_w.s1` | `crossing/reg:<the $paramod name>.s1[0]` and `.s1[1]` |
