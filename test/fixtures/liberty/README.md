# Liberty library fixtures

Small hand-written Liberty files with planted defects, for the `liberty`
engine (`lib/services/engines/liberty/`) and `lintcrux liberty-diff`
(`lib/services/liberty/liberty_diff.dart`). None is a vendor library and
none is characterised: the numbers only have to be read and compared.

The tables below were written before the code, from the Liberty format and
the rule definitions, and are the oracle the tests check against. Each table
is the **complete** expected set of its run: a finding the table does not
list is a defect in the code, not in the table. A row's place in a file is
an `@`-marker comment on the line the finding cites (`/* @tt-NAND2-A */`),
so the tests find the line in the file itself, never in the code under test.

All rule ids below are under `liberty/`.

## Three corners of one library `fx`

`fx_tt.lib` (`library (fx_tt_025C_1v80)`, the reference corner, listed
first), `fx_ss.lib` and `fx_ff.lib`. Base cells, identical in every corner
unless a row says otherwise: `INV`, `BUF`, `NAND2`, `XOR2`, `DFF`
(`ff (IQ, IQN)`), `TIEHI` (output `Y` `"1"`, `related_power_pin` only) and
`TIELO` (output `Y` `"0"`, `related_ground_pin` only). Every cell has
`pg_pin (VPWR)` (`primary_power`) and `pg_pin (VGND)` (`primary_ground`), and
every other signal pin has `related_power_pin : VPWR` and
`related_ground_pin : VGND`.

Run: `--liberty fx_tt.lib --liberty fx_ss.lib --liberty fx_ff.lib`.
16 findings.

| # | Planted | Expected (cited at) | Related |
|---|---|---|---|
| 1 | `fx_ss` `NAND2` pin `B` direction `inout` | `pin-mismatch-across-corners` at `@ss-NAND2-B` (1) | `@tt-NAND2-B` |
| 2 | `fx_ff` `BUF` has an extra input pin `EN` | `pin-mismatch-across-corners` at `@ff-BUF-EN` (1) | |
| 3 | `fx_ff` `INV` `Y` function `"A"` (reference `"!A"`) | `pin-mismatch-across-corners` at `@ff-INV-Y-function` (1) | `@tt-INV-Y-function` |
| 4 | `fx_tt` `NAND2` `Y` is `"!(A&B)"`, `fx_ss` writes `"!A+!B"` | nothing: equal truth tables | |
| 5 | `fx_ss` `DFF` has no `pg_pin (VGND)`; its pins still say `related_ground_pin : VGND` | `pg-pin-mismatch-across-corners` at `@ss-DFF` (1); `unknown-related-pin` at `@ss-DFF-D-ground`, `@ss-DFF-CK-ground`, `@ss-DFF-Q-ground`, `@ss-DFF-QN-ground` (4) | `@tt-DFF-VGND` for the first |
| 6 | `fx_ff` `INV` `VGND` `pg_type : primary_power` | `pg-pin-mismatch-across-corners` at `@ff-INV-VGND-type` (1) | |
| 7 | `XOR2` in `fx_tt` and `fx_ff`, not in `fx_ss` | `cell-missing-from-corner` at `@ss-library` (1) | |
| 8 | `fx_tt` `NAND2` pin `A` has no `related_power_pin` | `missing-related-power-pin` at `@tt-NAND2-A` (1); related pins are not compared across corners | |
| 9 | `TIEHI`, `TIELO` as described | nothing: a constant-`1` output needs no ground pin, a constant-`0` output no power pin | |
| 10 | `fx_tt` `BUF` pin `A` `related_ground_pin : VSS` | `unknown-related-pin` at `@tt-BUF-A-ground` (1) | |
| 11 | `fx_tt` `DFF` `next_state : "D &"` | `function-unparseable` at `@tt-DFF-next-state` (1); `ff` expressions are not compared across corners | |
| 12 | `fx_tt` `XOR2` `Y` function `"A ^ C"` (no pin `C`); `fx_ff` keeps `"A^B"` | `function-unknown-name` at `@tt-XOR2-Y-function` (1); no cross-corner function finding on `fx_ff` `XOR2`: a function with its own finding is left out of the comparison | |
| 13 | `fx_tt` declares `INV` twice, both declarations identical | `duplicate-cell` at `@tt-INV-duplicate` (1); the first declaration is the one checked | |
| 14 | `fx_ff` `BUF` `dont_use : true`, unset in the other corners | `cell-attribute-mismatch-across-corners` at `@ff-BUF-dont-use` (1) | |

Total: 1+1+1+5+1+1+1+1+1+1+1+1 = 16.

## The other runs over these files

Each is also a complete set.

| Run | Expected |
|---|---|
| `fx_tt.lib.gz` (the same bytes gzipped, made by the test) in place of `fx_tt.lib` | the same 16, citing the `.gz` path |
| `--liberty fx_tt.lib` alone | `single-corner` at `@tt-library` and fx_tt's five per-file findings (rows 8, 10, 11, 12, 13): 6 |
| `--liberty fx_tt.lib --liberty other.lib` (`other.lib`: cells `AND2`, `OR2`, clean) | `group-mismatch` at `@other-library`, naming both files, related `@tt-library`; fx_tt's five per-file findings; no `cell-missing-from-corner`: 6 |
| `--liberty fx_tt.lib --liberty broken.lib` (`broken.lib`: a cell group never closed) | `parse-failed` in `broken.lib` at the line the parser gives, carrying the analysis-failed mark; fx_tt's five per-file findings; no cross-corner finding: 6 |
| `--liberty nopg.lib` alone (`nopg.lib`: cells `INV`, `NAND2` without `pg_pin` or related pins) | `single-corner` only: a cell without `pg_pin` needs no related pins |

## Storage banks and bus members (`banks/`)

`banks_tt.lib` (the reference corner) and `banks_ss.lib`, two corners of one
library. Every cell has `pg_pin (VPWR)` and `pg_pin (VGND)` and every signal
pin, bus and bus member gives both related pins. Cells, identical in both
corners unless a row says otherwise:

- `DFF4`, a 4-bit multi-bit flop: `bus (D)` and `bus (Q)` of `[3:0]`, clock
  `CK`, `ff_bank (IQ, IQN, 4)`, and `Q`'s function `"IQ"`;
- `DFF2`, two flops in one cell: two `ff` groups, `ff (IQ0, IQN0)` and
  `ff (IQ1, IQN1)`, outputs `Q0` (`"IQ0"`) and `Q1` (`"IQ1"`);
- `ICG`, a clock gate described by `statetable ("CK EN", "IQ")`, output
  `GCK` with function `"CK & IQ"`;
- `BUS2`, a buffer of a 2-bit bus: `bus (A)` input and `bus (Y)` output of
  `[1:0]`, with `pin (Y[0])` function `"A[0]"` and `pin (Y[1])` function
  `"A[1]"` declared inside `bus (Y)`.

Run: `--liberty banks_tt.lib --liberty banks_ss.lib`. 1 finding.

| # | Planted | Expected (cited at) | Related |
|---|---|---|---|
| 1 | `DFF4`'s state variables come from `ff_bank`, `DFF2`'s from two `ff` groups, `ICG`'s from `statetable` | nothing: a function may name the state variables of every storage group of its cell | |
| 2 | `banks_ss` `BUS2` `pin (Y[1])` inside `bus (Y)` has function `"!A[1]"` | `pin-mismatch-across-corners` at `@ss-BUS2-Y1-function` (1) | `@tt-BUS2-Y1-function` |

`lintcrux liberty-diff banks_tt.lib banks_ss.lib`: one change, the function
of `Y[1]` in `BUS2`, `A[1] -> !A[1]`, old location `@tt-BUS2-Y1-function`,
new location `@ss-BUS2-Y1-function`.

## Several storage groups in one cell (`storage/`)

`storage_tt.lib`, one corner, no `pg_pin`s. Cells:

- `MIXED`, an `ff_bank (IQ, IQN, 2)` and an `ff (X, XN)`; `Q` is
  `"IQ & X"`, `QN` is `"XN"`;
- `TWOFF`, two `ff` groups, `ff (IQ0, IQN0)` and `ff (IQ1, IQN1)`; `Q0` is
  `"IQ0"`, `Q1` is `"IQ11"` (no such state variable);
- `BANKFF`, an `ff_bank (IQ, IQN, 2)` and an `ff (X, XN)`; `Q` is
  `"IQ & XX"` (no such state variable).

Run: `--liberty storage_tt.lib`. 3 findings (two rule findings and the
`single-corner` note).

| # | Planted | Expected (cited at) | Related |
|---|---|---|---|
| 1 | `MIXED`: the state variables of the bank and of the `ff` | nothing: a function may name the state variables of every storage group of its cell | |
| 2 | `TWOFF` `Q1` function `"IQ11"` | `function-unknown-name` at `@st-TWOFF-Q1-function` (1) | |
| 3 | `BANKFF` `Q` function `"IQ & XX"` | `function-unknown-name` at `@st-BANKFF-Q-function` (1) | |
| 4 | one file | `single-corner` at `@st-library` (1) | |

## Grouping (`groups/`)

`std_tt.lib` and `std_ss.lib` (clean, cells `INV`, `NAND2`) and `sram.lib`
(clean, one cell `SRAM32X8`).

| Run | Expected (complete) |
|---|---|
| `--liberty-group std=std_tt.lib --liberty-group std=std_ss.lib --liberty-group macro=sram.lib` | one `single-corner` note for group `macro`, at `@sram-library`; no `group-mismatch`, no `cell-missing-from-corner` |
| the same three files as plain `--liberty` | one `group-mismatch` at `@sram-library`, naming `std_tt.lib` and `sram.lib`; no `cell-missing-from-corner` |
| a project with `libertyGroups: {std: [std_tt.lib, std_ss.lib], macro: [sram.lib]}` | the same as the first row |

## Library diff (`diff/`)

`old.lib` (`leakage_power_unit : "1nW"`; cells `INV`, `NAND2`, `OLD1`) and
`new.lib` (`leakage_power_unit : "1pW"`; cells `INV`, `NAND2`, `NEW1`).
`lintcrux liberty-diff old.lib new.lib`:

| Planted | Expected |
|---|---|
| `leakage_power_unit` `1nW` to `1pW` | one unit change, at library level, listed first |
| `OLD1` only in old, `NEW1` only in new | removed `OLD1`, added `NEW1` |
| `INV` `cell_leakage_power` 1.5 (nW) old, 1500 (pW) new | no leakage change: both are 1.5e-9 W |
| `NAND2` `cell_leakage_power` 2.0 (nW) old, 2500 (pW) new | leakage changed, 2.0e-9 W to 2.5e-9 W, +25% |
| `NAND2` `area` 3.75 to 4.0 | area changed, +6.67% (compared as written: Liberty area has no unit) |
| `INV` `Y` `"!A"` old, `"A'"` new | no function change: equal truth tables |
| `NAND2` gains input `C`, `Y` becomes `"!(A&B&C)"` | pin `C` added; function of `Y` changed |

Nothing else changes; the complete change list is those seven entries
(the unit, two cells, and in `NAND2` the pin, the function, the area and
the leakage). The text output is `diff/expected.txt`; the `--json` body's
`changes` array holds the same entries, kind by kind, in the same order.

`old_groups.lib` and `new_groups.lib` (gf180mcu style: no
`cell_leakage_power`, `leakage_power` groups only, both `1nW`): `NAND2`'s
`leakage_power` group `when : "A&B"` goes from 1.0 to 1.2. Expected: that
group's value changed, +20%, and nothing else (the `"!A&!B"` group is
unchanged at 0.5).

`dir_old/` and `dir_new/` hold `cells.lib`, identical in both, and
`dir_old/extra.lib`, which `dir_new/` lacks. Expected: no change in
`cells.lib`, and `extra.lib` reported as a file only in the old directory.

Exit status: 0 (`completed`) for every run above, changes or not; with
`--fail-on-change`, 1 (`failed_gate`) for every run above except one of
`dir_old/cells.lib` against `dir_new/cells.lib`, which gives 0. An unreadable
file (`broken.lib` against `old.lib`) is `input_error`, exit 65, and so are
two directories with no Liberty file at their top level (the files only in a
subdirectory, as a PDK release keeps them), with or without
`--fail-on-change`: only the top level is searched, and comparing nothing
is never "no changes".
