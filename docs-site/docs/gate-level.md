# Gate-level netlists

From LintCrux 2.1, the `gatelevel` engine checks a gate-level netlist against the Liberty files of its cells: instances of cells that must not be used, cell inputs tied straight to a constant or a supply net instead of through a tie cell, and cell inputs left floating. It is for netlists edited by hand or after the flow (an ECO, a mixed-signal top built from cells) and for netlists from flows that do not check these things themselves. Its findings are ordinary violations: each sits on the netlist line of the instance it is about, names the instance by its full hierarchical path, and filters, waives, baselines and exports to SARIF the same way as every other engine's. The engine is Open core.

## Running it {#running}

Give the netlist as a source and its cells as Liberty files, on the command line or in the project file (see [Liberty libraries](liberty.md#naming)):

```
lintcrux top.v --top top --liberty hd_tt.lib
lintcrux top.v --top top --liberty hd_tt.lib \
         --dont-use-list drc_exclude.cells --supply-net VCCIO
```

The engine runs whenever the run names Liberty files and has Verilog or SystemVerilog sources, whatever the project's `enabledEngineIds` says; `--engine` replaces the selection for one run. Named by `--engine gatelevel`, by `enabledEngineIds` or by an organization policy in a run that names no Liberty file, it does not run and the run says so. Only instances whose type is a cell of the Liberty files are checked, so a top in RTL with a few hand-placed cells is checked on those cells, and pure RTL is never checked.

The netlist is read through Yosys (the binary set under **Settings > Engines > Yosys check**, or `--yosys-path`): each Liberty file is read for the cells' pins, then the netlist, and the design is flattened so an instance deep in the hierarchy is checked with the constants its parents pass down. A gate-level netlist of millions of cells is read as a stream, never held in memory whole.

Give the netlist **without power connections**. Yosys reads only a cell's signal pins from Liberty, so a netlist that connects `VPWR` or `VDD` pins cannot be read and gives `gatelevel/powered-netlist` instead of a result. Flows such as LibreLane write both forms.

## Project inputs {#inputs}

Three project file keys, each with a command-line flag that adds to it for one run:

| Key | Flag (repeatable) | What |
|---|---|---|
| `dontUseCellLists` | `--dont-use-list <file>` | Files of cell names whose instances are reported as if Liberty marked them `dont_use`: one name or `*` / `?` pattern per line, `#` comments (the format of sky130's `drc_exclude.cells`). No list is applied unless you name one: sky130's `no_synth.cells`, for example, names clock buffers that a clock tree tool uses on purpose. |
| `tieCells` | `--tie-cell <cell>` | Cells (names or patterns) to treat as tie cells, besides every cell with an output whose Liberty function is the constant `0` or `1` (sky130 `conb_1`, IHP `tiehi` and `tielo`, gf180mcu `tieh` and `tiel`). |
| `supplyNets` | `--supply-net <net>` | Nets (names or patterns) to treat as supply nets, besides every `pg_pin` name of the Liberty cells (sky130 `VPWR`, `VGND`, `VPB`, `VNB`; gf180mcu `VDD`, `VSS`). For rails no cell names, such as `VCCIO`. |

A cell list is a file, so over the Model Context Protocol a project that names one outside the server's root is refused, like a source. The flags are command line only.

## The rules {#rules}

| Rule | Severity | Reported at |
|---|---|---|
| [`gatelevel/dont-use-instance`](#dont-use-instance) | Warning | The instance |
| [`gatelevel/input-tied-to-constant`](#input-tied-to-constant) | Warning | The instance |
| [`gatelevel/input-tied-to-supply-net`](#input-tied-to-supply-net) | Warning | The instance |
| [`gatelevel/floating-input`](#floating-input) | Error | The instance |
| [`gatelevel/powered-netlist`](#powered-netlist) | Error | The first source file |
| [`gatelevel/elaboration-failed`](#elaboration-failed) | Error | The first source file, or the file that could not be read |

Multiply driven nets and a cell input on a declared wire that nothing drives are reported by the Yosys check (`yosys/multiple-drivers`, `yosys/undriven-wire`), which reads the same Liberty files, so each case is reported once.

### gatelevel/dont-use-instance {#dont-use-instance}

An instance of a cell that a Liberty file marks `dont_use : true` (in any corner), or that a cell list names. A cell with no output pin (fill, decap, tap and antenna cells) is not reported: place and route inserts those on purpose and they cannot change the logic.

### gatelevel/input-tied-to-constant {#input-tied-to-constant}

An input of a cell that is not a tie cell is tied straight to a constant: a literal such as `1'b1`, a `supply0` or `supply1` net, or a constant passed down through a submodule's port. A tie cell keeps a constant input clean of the supply's noise and gives the input a driver a tool can size and check.

### gatelevel/input-tied-to-supply-net {#input-tied-to-supply-net}

An input of a cell that is not a tie cell is connected to a supply net kept as an ordinary port or wire (`input VPWR`, or `wire VDD = VPWR`). A net counts as a supply net when one of its names, or the last part of a flattened name (`u_core.VDD`), is a supply name exactly: `VPWR_EN` is not `VPWR`.

### gatelevel/floating-input {#floating-input}

An input pin of a cell is left out of the instance, connected to nothing (`.A()`), or connected to an undefined value (`1'bx` or `1'bz`).

### gatelevel/powered-netlist {#powered-netlist}

The netlist connects power and ground pins, which Yosys does not read from Liberty, so nothing was checked. The finding carries the analysis-failed marker, so the headless binary exits `3`: it is never a pass. Give the netlist without power connections.

### gatelevel/elaboration-failed {#elaboration-failed}

Nothing was checked: Yosys could not read the netlist over the Liberty cells (an instance of a cell no Liberty file declares, a syntax error), a Liberty file or cell list could not be read, or a source in a language the engine does not read was left out. The finding carries the analysis-failed marker, and the message gives the reason.

## What it does not check {#not-checked}

Fanout and load against `max_fanout` and `max_capacitance` are not checked: a static timing tool such as OpenSTA answers that correctly with wire load or parasitics (`report_check_types -max_capacitance -max_fanout`), which a sum of pin capacitances cannot. Power and ground pin connectivity is not checked either, since the netlist is read without power connections.
