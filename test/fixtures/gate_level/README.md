# Gate-level fixtures

Hand-written netlists and Liberty cells with planted defects for the
`gatelevel` engine and for the `yosys` engine reading Liberty files. Never a
vendor library. The tables below were written **before** the engine code:
they are the expected findings, derived by hand from the files and from
what Yosys keeps in its `write_json` netlist (a constant is the bit `"0"` or
`"1"`, an undriven pin `"x"`, an empty connection `[]`, an omitted pin no
entry at all). A finding the code gives that is not in a table is a defect
in the code, not in the table.

## Files

| File | What |
|---|---|
| `cells.lib` | `INV`, `NAND2`, `NAND2_LP2`, `BUF_X16` (`dont_use`), `FILL` (`dont_use`, no signal pin), `ANT` (`dont_use`, input `DIODE`, no output), `TIEHI` (`"1"`), `TIELO` (`"0"`), `TIEMUX` (input `EN`, output `"1"`: a tie cell by its function that has an input), `TIEBUF` (input `A`, output `"A"`: a tie cell only when a project lists it); every cell has `pg_pin`s `VPWR` and `VGND` |
| `exclude.cells` | A project cell list: a `#` comment and `NAND2_LP*` |
| `top.v` | The netlist below, unpowered, with top ports `VPWR`, `VCCIO`, `VPWR_EN` and `wire VDD = VPWR` |
| `powered.v` | An `INV` with `.VPWR(VPWR)` and `.VGND(VGND)` connected |
| `multi.v`, `cells_bad.lib` | The `yosys` engine's cache key case |
| `top.flat.json` | What Yosys 0.70 wrote for `top.v`, for the checks' unit tests on a machine without Yosys (below) |

`top.flat.json` was recorded with
`yosys -q -p "read_liberty -lib cells.lib; read_verilog top.v; hierarchy -check -top top; proc; flatten; write_json top.flat.json"`
(the engine's own script), then the directory prefix of every `src`
attribute removed so the file names only `top.v`. Nothing else was
edited; the key order is Yosys's (net names after cells).

## `top.v` with `--liberty cells.lib --dont-use-list exclude.cells --supply-net VCCIO --tie-cell TIEBUF`

The complete set for the `gatelevel` engine: 11 findings. Lines are
`top.v`'s.

| # | Instance | Line | Planted | Expected |
|---|---|---|---|---|
| 1 | `u_const` | 23 | `NAND2 .B(1'b1)` | `gatelevel/input-tied-to-constant`, pin `B`, constant 1 |
| 2 | `u_tied` | 25 | `NAND2 .B(hi)`, `hi` driven by `TIEHI u_tie` | **nothing** |
| 3 | `u_vdd` | 26 | `INV .A(vdd)`, `supply1 vdd` | `gatelevel/input-tied-to-constant`, pin `A`, constant 1 |
| 4 | `u_leaf.u_inv` | 5 | `leaf u_leaf (.t(1'b0))`, inside `INV .A(t)` | `gatelevel/input-tied-to-constant`, pin `A`, constant 0, instance path `u_leaf.u_inv` (proves `flatten`) |
| 5 | `u_vpwr` | 28 | `INV .A(VPWR)` (a top port named after a `pg_pin`) | `gatelevel/input-tied-to-supply-net`, pin `A`, net `VPWR` |
| 6 | `u_alias` | 29 | `INV .A(VDD)`, `VDD` assigned from `VPWR` | `gatelevel/input-tied-to-supply-net`, pin `A` (the bit also carries the name `VPWR`) |
| 7 | `u_io` | 30 | `INV .A(VCCIO)` | `gatelevel/input-tied-to-supply-net`, net `VCCIO` (from `--supply-net`; without it, nothing) |
| 8 | `u_en` | 31 | `INV .A(VPWR_EN)` | **nothing** (supply names match exactly, never as a prefix) |
| 9 | `u_big` | 32 | `BUF_X16` | `gatelevel/dont-use-instance` (Liberty `dont_use`) |
| 10 | `u_lp` | 33 | `NAND2_LP2` | `gatelevel/dont-use-instance` (the project list, `NAND2_LP*`) |
| 11 | `u_fill`, `u_ant` | 34, 35 | `FILL`, `ANT .DIODE(a)` | **nothing** (`dont_use`, but no output pin) |
| 12 | `u_empty` | 36 | `INV .A()` | `gatelevel/floating-input`, pin `A` |
| 13 | `u_omit` | 37 | `NAND2` without `.B` | `gatelevel/floating-input`, pin `B` |
| 14 | `u_x` | 38 | `INV .A(1'bx)` | `gatelevel/floating-input`, pin `A` |
| 15 | `u_undriven` | 39 | `INV .A(w)`, `w` never driven | **no** `gatelevel` finding: Yosys's `yosys/undriven-wire` |
| 16 | `u_m1`, `u_m2` | 40, 41 | two `INV` outputs on `w_multi` | **no** `gatelevel` finding: Yosys's `yosys/multiple-drivers` |
| 17 | `u_tie` | 24 | `TIEHI` | **nothing** (no input) |
| 18 | `u_tiemux` | 42 | `TIEMUX .EN(1'b1)` | **nothing** (a tie cell by its function `"1"`; its input may be tied) |
| 19 | `u_tiebuf` | 43 | `TIEBUF .A(VPWR)` | **nothing** with `--tie-cell TIEBUF`; without it, `gatelevel/input-tied-to-supply-net`, pin `A`, net `VPWR` |

Rows 18 and 19 were added for the review of lintcrux-40, before the test
that reads them: the tie-cell exemption had no fixture cell with an input.

Total: rows 1, 3, 4, 5, 6, 7, 9, 10, 12, 13, 14 = 11.

Without `--supply-net VCCIO`: the same less row 7, 10 findings. Without
`--dont-use-list exclude.cells`: the same less row 10. Without
`--tie-cell TIEBUF`: the same plus row 19's finding, 12.

The `yosys` engine over the same run, which now reads `cells.lib` with
`read_liberty -lib` before the netlist: `yosys/undriven-wire` for `w` and
`yosys/multiple-drivers` for `w_multi`, and nothing about the `gatelevel`
rows. Without the Liberty file Yosys stops on the unknown cells.

## `powered.v` with `--liberty cells.lib`

One `gatelevel/powered-netlist`, analysis failed, and nothing else: the
netlist connects `VPWR`, a `pg_pin` of `INV`, which the Liberty black box
does not have. Never a pass.

## The `yosys` engine's cache key, with the cache on

1. `multi.v` with a copy of `cells_bad.lib` (`INV` `Y` declared `input`):
   `yosys/undriven-wire` on `w_multi` (and on `y`), no
   `yosys/multiple-drivers`.
2. The same copy edited in place so `Y` is `output`, run again:
   `yosys/multiple-drivers` on `w_multi`, and the undriven findings gone. A
   stale replay would report step 1.
3. `multi.v` without `--liberty` (Yosys stops on the unknown cell `INV`),
   then with it: the second run is not served from the first run's entry.
