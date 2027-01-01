# Project file format (`.lintcrux`)

```json
{
  "version": 1,
  "name": "my-soc",
  "rootPath": ".",
  "language": "systemverilog",
  "sourceFiles": ["rtl/top.sv", "rtl/decode.sv"],
  "includePaths": ["rtl/include"],
  "defines": {"SYNTHESIS": "1"},
  "topModule": "top",
  "enabledEngineIds": ["verilator", "verible", "slang"],
  "severityOverrides": {
    "verilator/UNUSEDSIGNAL": "note"
  },
  "perEngineOptions": {
    "verilator": {"warnFlags": ["all", "no-DECLFILENAME"]},
    "verible": {"ruleProfile": "lowrisc"}
  }
}
```

| Key | Type | Meaning |
|---|---|---|
| `version` | int | **Required.** Must be `1`; any other value is rejected on load. |
| `name` | string | **Required.** Display name. |
| `rootPath` | string | **Required.** A relative value (e.g. `"."`) is replaced by the directory holding the `.lintcrux` file; an absolute value is used as written. |
| `language` | string | `verilog`, `systemverilog` (default), `vhdl`, or `mixed`. |
| `sourceFiles` | string list | Relative paths resolve against the project file's directory. |
| `sourceFileLanguages` | map | Per-file language override: path → `auto`, `verilog`, `systemverilog`, or `vhdl`. |
| `includePaths` | string list | Relative paths resolve like `sourceFiles`. |
| `defines` | map | Macro name → value; an empty value defines the bare name. |
| `parameters` | map | From 1.2: top-level parameter overrides, name → value. See [below](#parameters). |
| `topModule` | string | Top module / entity. |
| `enabledEngineIds` | string list | Engines to run. **Empty or omitted means every registered engine.** |
| `severityOverrides` | map | Engine-namespaced rule id → `fatal`, `error`, `warning`, `note`, or `none`. |
| `perEngineOptions` | map | Engine id → options object (below). |

Unknown keys are silently ignored (forward-compatible); a present key
with the wrong type is an error. Files saved by the app also carry
`filterPresets` (the presets saved from the violation table's
**Filter preset** dropdown) and `customRegexRules` (used by LintCrux
Pro); both may be omitted.

Projects created by `--import-edam` also carry a
`sourceFileProvenance` map: source path → the FuseSoC core
(`vendor:library:name:version`) that contributed the file. It is
informational; missing keys simply mean "origin unknown / this
project".

## `projectId` {#project-id}

From LintCrux 1.2, a project can declare an identity that is the same on every machine:

```json
"projectId": "soc-top"
```

| Key | Type | Meaning |
|---|---|---|
| `projectId` | string | 1 to 64 letters, digits, `.`, `_` or `-`. Commit it with the project file. Anything that keys a project across machines uses it, because an absolute checkout path differs on every machine and in CI. A value outside that set is rejected on load with a message that names the rule. Omitted when the project declares none, so a project file from an earlier release loads and saves unchanged. |

LintCrux never adds the key for you. Pick a short name once and keep it: changing it later starts a new history. The Enterprise [team database](../team-database.md) pools runs under it.

## `parameters` {#parameters}

From LintCrux 1.2, a project can set top-level parameters of the design, so every engine that elaborates it sees the same configuration:

```json
"topModule": "edubos5",
"parameters": {"EN_WAIT4REGS": 1}
```

| Key | Type | Meaning |
|---|---|---|
| `parameters` | map | Parameter name → value. A value is a number (`1`, `-4`, `8'hff`) or an identifier, written as a JSON string or a whole JSON number. String values, spaces and quotes are not accepted. A name that is not a Verilog identifier, or a value outside that set, is rejected on load with a message naming it. Omitted when empty, so a project file from an earlier release loads and saves unchanged. |

Each engine that elaborates the design receives them:

| Engine | How it is passed |
|---|---|
| `verilator` | `-G<name>=<value>`, before `perEngineOptions.verilator.extraOptions`, so a `-G` written there still wins |
| `slang` | `-G <name>=<value>` |
| `yosys`, `cdc`, `constraints` | `hierarchy -chparam <name> <value>` on the top module, or `-G <name>=<value>` when Yosys reads SystemVerilog with yosys-slang |

`verible`, `svlint` and `ghdl` read files without elaborating a top module, so the parameters do not apply to them. The Yosys-based engines apply a parameter to the module `topModule` names, so a project that sets `parameters` for them needs a `topModule` (or `--top`); without one their run fails rather than linting the default configuration.

On the command line, `--param NAME=VALUE` (repeatable) sets a parameter for one run, on top of the project's own. See [Lint every configuration of a parameterized core](../cookbook-parameterised-core.md).

## `testModePins` {#test-mode-pins}

From LintCrux 2.1, a project can name the input ports held at a constant during test, such as the bypass of a reset synchronizer:

```json
"testModePins": {"test_mode": 0}
```

| Key | Type | Meaning |
|---|---|---|
| `testModePins` | map | Port name → `0` or `1`, as a JSON number. A name that is not a port name, or another value, is rejected on load with a message naming it. Omitted when empty, so a project file from an earlier release loads and saves unchanged. |

The `cdc` engine treats each held pin as a constant, so logic it decides is not reported as [logic on an asynchronous reset](../cdc.md#async-reset), and the `checkrtl` engine is passed each as `-testmode <port>=<value>`. An SDC or XDC `set_case_analysis 0` or `1` on a port, in a file listed under `constraintFiles`, holds it too; `testModePins` wins over it. On the command line, `--test-mode PORT[=0|1]` (repeatable) holds a pin for one run, on top of the project's own.

## `constraintFiles` {#constraint-files}

From LintCrux 1.2, a project can list FPGA pin-constraint files:

```json
"constraintFiles": ["constraints/board.pcf"]
```

| Key | Type | Meaning |
|---|---|---|
| `constraintFiles` | string list | `.pcf`, `.lpf`, `.cst` or `.ccf` pin files, and from 2.1 `.sdc` or `.xdc` timing files, for the `constraints` engine to check against the design. Relative paths resolve against the project file's directory, like `sourceFiles`. The extension picks the format. Omitted when empty, so a project without constraint files is saved exactly as before; a project file from an earlier release loads unchanged. |

The files are not sources: no other engine reads them. A project whose
`enabledEngineIds` is not empty runs the check only when that list
includes `constraints`. See [Pin constraints](../pin-constraints.md).

## `libertyFiles` and `libertyGroups` {#liberty-files}

From LintCrux 2.1, a project can list Liberty library files for the `liberty` engine:

```json
"libertyFiles": ["lib/hd_tt.lib", "lib/hd_ss.lib.gz", "lib/hd_ff.lib"],
"libertyGroups": {"sram": ["macros/sram_tt.lib", "macros/sram_ss.lib"]}
```

| Key | Type | Meaning |
|---|---|---|
| `libertyFiles` | string list | `.lib`, `.lib.gz`, `.liberty` or `.liberty.gz` files: the corners of one library, the group named `default`. The first is the reference corner the others are compared with. |
| `libertyGroups` | object of string lists | More libraries, each checked on its own: group name to the files of its corners, in order. A group named `default` adds to `libertyFiles`. Two groups are never compared with each other. |

Relative paths resolve against the project file's directory, like `sourceFiles`. Both keys are omitted when empty, so a project without Liberty files is saved exactly as before. The files are not sources, and a project may list Liberty files and no sources at all: it is then a library check. The `liberty` engine runs whenever the project lists Liberty files, whatever `enabledEngineIds` says. See [Liberty libraries](../liberty.md).

## `dontUseCellLists`, `tieCells` and `supplyNets` {#gate-level-inputs}

From LintCrux 2.1, three keys feed the `gatelevel` engine, which checks a gate-level netlist against the Liberty files:

```json
"dontUseCellLists": ["pdk/drc_exclude.cells"],
"tieCells": ["MYTIE*"],
"supplyNets": ["VCCIO"]
```

| Key | Type | Meaning |
|---|---|---|
| `dontUseCellLists` | string list | Files of cell names (one name or `*` / `?` pattern per line, `#` comments) whose instances are reported as `dont_use`, besides the cells Liberty marks. Relative paths resolve against the project file's directory. |
| `tieCells` | string list | Cell names or patterns treated as tie cells, besides the cells with a constant Liberty output function. |
| `supplyNets` | string list | Net names or patterns treated as supply nets, besides every Liberty `pg_pin` name. |

Each key is omitted when empty. A cell list that does not exist fails the load. See [Gate-level netlists](../gate-level.md#inputs).

## Raw flags for any engine {#extra-options}

From 1.2.1, `extraOptions` (a list of strings) is accepted under `verilator`, `verible`, `slang`, `svlint` and `ghdl`. The entries are appended to that engine's command line, after the flags LintCrux sets itself and before the source files, and are passed as written: one list entry is one argument, so `["--std", "08"]`, not `["--std 08"]`. Put the flags a design needs in the project file and the whole team and every CI job run the same command.

```json
"perEngineOptions": {
  "slang": {"extraOptions": ["--allow-toplevel-iface-ports"]}
}
```

These flags are the project's. The binary path and per-machine arguments in `Settings → Engines` are separate and apply to every project on the machine.

A flag the tool does not accept is a failed run (exit code `3` from the headless binary), not a clean one. Prefer a named key where one exists (`ghdl.std`, `verilator.warnFlags`) and use `extraOptions` for the rest.

## Where the engines run {#engine-working-directory}

Every engine runs in the project root: the folder that holds the `.lintcrux` file, or, for loose source files on the command line, their common ancestor. A relative path in `perEngineOptions` (`waiverFiles`, `configPath`) resolves against it, so the result does not depend on which source file comes first or where LintCrux was started. Sources may be in any number of folders.

A diagnostic that LintCrux cannot place in a source file, from slang or GHDL, fails the run with exit code `3` and names the line. It is never dropped: a run that lost a finding does not report clean.

## `perEngineOptions.verilator`

| Key | Type | Meaning |
|---|---|---|
| `warnFlags` | string list | Verilator `-W*` selectors without the leading `-W` (e.g. `["all", "no-DECLFILENAME"]`). Omit for the default `["all"]`; an explicit empty list means "no opt-in warnings". |
| `extraOptions` | string list | Raw flags appended to the Verilator command line (e.g. `-G` parameter overrides from an EDAM import). Every engine with a command line takes this key: see [Raw flags for any engine](#extra-options). From 1.2, set parameters every engine should see in [`parameters`](#parameters) instead. |
| `waiverFiles` | string list | Verilator `.vlt` waiver/config files, passed after the flags and before the sources. Populated by `--import-edam` from `file_type: vlt` entries; only Verilator sees them. |

## `perEngineOptions.verible`

| Key | Type | Meaning |
|---|---|---|
| `ruleProfile` | string | Name of a curated Verible rule profile (see below). Omit to run Verible's own defaults. |
| `rulesConfigSearch` | bool | Pass `--rules_config_search` so Verible discovers a `.rules.verible_lint` walking up from each file. Implied when the project root holds a `.rules.verible_lint`. |
| `textModeFallback` | bool | Skip the structured-output attempt and parse text directly. |
| `extraOptions` | string list | From 1.2.1. Raw flags for `verible-verilog-lint`; see [Raw flags for any engine](#extra-options). |

## `perEngineOptions.slang`

| Key | Type | Meaning |
|---|---|---|
| `textModeFallback` | bool | Skip `--diag-json` and parse slang's text diagnostics. |
| `extraOptions` | string list | From 1.2.1. Raw slang flags, for example `["--allow-toplevel-iface-ports"]` to lint a block that has interface ports as its own top. See [Raw flags for any engine](#extra-options). |

slang runs from the project root, so a design with sources in several folders is reported in full. A source or include path outside the root is reported by its absolute path.

## `perEngineOptions.svlint`

| Key | Type | Meaning |
|---|---|---|
| `configPath` | string | Passed as `--config <path>`. A relative path resolves against the project root, which svlint runs from. |
| `extraOptions` | string list | From 1.2.1. Raw svlint flags; see [Raw flags for any engine](#extra-options). |

Svlint has no structured output mode; LintCrux parses its default report, which is the only svlint output that names the rule. A non-zero exit that reports no finding (an option svlint does not know, a source it cannot open) is an engine failure, not a clean run.

## `perEngineOptions.yosys`

| Key | Type | Meaning |
|---|---|---|
| `workingDirectory` | string | The directory Yosys runs from, relative to the project root or absolute. Defaults to the project root. A relative path in `$readmemh` or `$readmemb` resolves against it, so a design that loads a memory image gives the same answer wherever LintCrux was started from. |

## `perEngineOptions.cdc`

| Key | Type | Meaning |
|---|---|---|
| `workingDirectory` | string | As for `yosys`: CDC drives Yosys and resolves memory images the same way. |
| `blackboxedModules` | list of strings | From LintCrux 1.2. Modules yosys-slang reads as black boxes (ports kept, contents not elaborated), for a behavioral model it cannot lower, such as an analog macro's. Each entry is a bare module name; anything else fails the run before Yosys starts. Applies only when CDC reads SystemVerilog with yosys-slang (see [CDC](../cdc.md#systemverilog)). |
| `strict` | boolean | From LintCrux 2.1. `true` runs CDC in strict mode: every synchronizer stage must carry `ASYNC_REG`, and an inverter before a synchronizer is an error. Off unless `true`. `--cdc-strict` sets it for one run (see [CDC](../cdc.md#strict)). |
| `asyncInputs` | list of strings | From LintCrux 2.1. Top-level inputs that are asynchronous to every clock of the design, by port name; `*` and `?` match as in a glob, so `["*"]` names every input. Each bit becomes a crossing source in a domain of its own, `async:<port>`. An entry that matches no input is reported as a `cdc/analysis-note`. `--cdc-async-input` adds to it for one run (see [CDC](../cdc.md#inputs)). |

## `perEngineOptions.netlist`

| Key | Type | Meaning |
|---|---|---|
| `rules` | list of strings | From LintCrux 2.1. The [netlist rules](../netlist-rules.md) this project turns on, by name (`initial-value`, `iob-flop`, or with the prefix, `netlist/initial-value`). Every netlist rule is off by default; with the list absent or empty the engine does not run. A name that is no rule, or a value that is not a list, fails the run (`netlist/unknown-rule`). |
| `targetFamily` | string | From LintCrux 2.1. The FPGA family the design is synthesized for, which [`netlist/sync-in-srl`](../netlist-rules.md#sync-in-srl) maps it to: `"xilinx"`. Read only while that rule is on; without it, or with a family the rule does not know, the rule reports `netlist/needs-target-family` and the other rules still run. |
| `strobeNames` | list of strings | From LintCrux 2.1. The signal-name patterns [`netlist/strobe-from-logic`](../netlist-rules.md#strobe-from-logic) checks: a word matches the parts of a name between underscores, a pattern with `*` or `?` the whole name. Absent: `tick`, `*_tick`, `strobe*`, `*_stb`, `*_ce`, `clk_en`. A value that is not a list of strings, or names no pattern, fails the run while that rule is on (`netlist/invalid-option`). |
| `enableFanOut` | integer | From LintCrux 2.1. How many registers a net driven by logic must enable for [`netlist/enable-from-logic`](../netlist-rules.md#enable-from-logic) to report it. Absent: 4. A counter tick, a compare of a counter with a constant, is reported from 2 registers whatever this value. Anything but a whole number of 1 or more fails the run while that rule is on (`netlist/invalid-option`). |
| `workingDirectory` | string | As for `yosys`: the netlist engine drives Yosys and resolves memory images the same way. |

The Yosys-backed engines read each source under the language the project resolved for it (a declared language, else the extension), and pass the project's `includePaths` and `defines`.

## `perEngineOptions.rohd`

Not an engine: the place a project says where ROHD's source-trace files are, so
findings on ROHD-generated SystemVerilog can show their Dart source (ROHD 0.7 or
later; see [SystemVerilog generated by ROHD](../rohd.md)).

| Key | Type | Effect |
|---|---|---|
| `sidecar` | string, or list of strings | Source-trace files (`*.flc.json`), or folders holding them. Relative paths are against the project root. Used in addition to the `*.flc.json` files beside each `.sv` file. |

## `perEngineOptions.ghdl`

| Key | Type | Meaning |
|---|---|---|
| `warnFlags` | string list | GHDL warnings to enable, without the `--warn-` prefix. Omit for the default set (`binding`, `reserved`, `default-binding`, `library`, `shared`, `hide`, `unused`, `others`, `pure`); an explicit empty list enables none. |
| `std` | string | From 1.2.1. The VHDL standard, passed as `--std=<value>`: `87`, `93`, `93c`, `00`, `02`, `08` or `19`. Omit for GHDL's own default, `93c`. A design that uses `ieee.float_pkg` or other VHDL-2008 packages needs `"08"`; without it GHDL reports `unit "float_pkg" not found in library "ieee"` and every unit that depends on it as not analysed. A value that is not a string fails the run. |
| `syntaxOnly` | bool | From 1.2.1. `true` runs `ghdl -s` in place of `ghdl -a`: the same analysis and the same warnings, without GHDL generating code for every unit. Use it when a large generated design takes minutes or gigabytes under `-a` with an LLVM-backed GHDL. Default `false`. |
| `extraOptions` | string list | From 1.2.1. Raw GHDL flags, for example `["-frelaxed"]`; see [Raw flags for any engine](#extra-options). |

GHDL analyses the files in the order the project lists them, so a package must be listed before the units that use it. A list in the wrong order fails with `unit "..." not found in library "work"`; put generated files in dependency order in `sourceFiles`.

Example for a VHDL-2008 design:

```json
"perEngineOptions": {
  "ghdl": {
    "std": "08",
    "syntaxOnly": true,
    "extraOptions": ["-frelaxed"]
  }
}
```

### Rule profiles

A rule profile is a named, curated selection of `verible-verilog-lint`
rules. It changes **which checks the engine runs**: unlike a *filter
preset*, which filters the violation table after a run.

| `ruleProfile` | What it is |
|---|---|
| `lowrisc` | The lowRISC / OpenTitan Verilog style guide, as enforced by OpenTitan's own `lowrisc-styleguide.rules.verible_lint`: 41 rules including `line-length` at 100 columns, `localparam` names as CamelCase **or** ALL_CAPS, string parameters exempt from explicit storage types, and nested struct typedefs permitted. This is the guide Ibex and OpenTitan follow. |

The profile is emitted as `--ruleset=none --rules=<...>`, so it is a
closed, reproducible set rather than a delta on whatever Verible's
default selection happens to be in the installed release. With
`rulesConfigSearch` on, your own `.rules.verible_lint` is still
discovered and applied alongside it.

A `ruleProfile` value no profile claims **fails the run** with a
diagnostics entry rather than silently linting against the defaults.
