# Netlist rules

From LintCrux 2.1, the `netlist` engine runs LintCrux's own rules over the netlist Yosys elaborates from your design. Every netlist rule is off until a project turns it on: a project that turns none on runs the engine not at all, so it adds no run, no row in the run status and no Yosys requirement. The findings are ordinary violations: they land in the same table as your Verilator and Verible findings, sit on the declaration of the signal they are about, and filter, waive, baseline and export to SARIF the same way. The engine is Open core.

## Turning a rule on {#turning-on}

- **In the project file**, one line under `perEngineOptions`. See [Project file format](reference/project-file.md):

    ```json
    "perEngineOptions": { "netlist": { "rules": ["initial-value"] } }
    ```

    A rule can also be written with its prefix, `netlist/initial-value`. A project whose `enabledEngineIds` lists its engines does not need to add `netlist` there: turning a rule on is enough.

- **In the app**, `Settings → Engines → Rules off by default` has one switch per rule. The switch writes the same line to the open project's `.lintcrux` file, so a command-line run of the project, and everyone who opens it, runs the same rules. Without an open project the switches are off and disabled.

On the command line, `--engine netlist` selects the engine on its own. Named that way, or in `enabledEngineIds`, with no rule turned on, it reports [`netlist/no-rules-enabled`](#did-not-run) rather than a clean run.

The engine needs `yosys`, found the same way the [CDC engine](cdc.md#running) finds it: on `PATH`, or wherever the **Yosys check** entry in `Settings → Engines` or `--yosys-path` points. SystemVerilog is read with yosys-slang when that Yosys has it (the [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) does) and with Yosys's built-in reader otherwise. Unlike the CDC engine, it reads `initial` blocks: a `$readmemh` whose file Yosys cannot find stops the read. Yosys looks for that file from the project root, or from the directory `perEngineOptions.netlist.workingDirectory` names.

## The rules {#rules}

| Rule | Severity | Reported at |
|---|---|---|
| [`netlist/initial-value`](#initial-value) | Warning | The declaration of each signal that starts from an initial value |

### netlist/initial-value {#initial-value}

A signal that gets its start value from an initializer or an `initial` block rather than from a reset:

```systemverilog
output logic q = 1'b0          // an initializer on an output port
logic [3:0] cnt = '0;          // an initializer on a variable
logic flag;
initial flag = 1'b1;           // a value set in an initial block
```

Simulation starts from the value. Some FPGA synthesis does not: Gowin synthesis drops an initial value on an output port and warns with EX2478, so the chip starts from something else and the two disagree. Xilinx, Intel and Lattice iCE40 synthesis honours an initial value on a register, and some designs rely on it, which is why the rule is off by default. Turn it on for a design that must start the same way on every family, and give each flip-flop its start value from its reset.

One finding per signal, at its declaration line, naming the value (`4'b0000`). A value set in an `initial` block is reported at the signal's declaration, not at the block. In a design read with yosys-slang, each instance of a module is its own signal (`u_rx.cnt`), so a module instantiated three times gives three findings on the same line.

Not findings:

- memory and ROM contents: an array initializer, or `$readmemh` and `$readmemb` into an array;
- parameters and localparams;
- net declaration assignments (`wire [3:0] w = a + 1;`);
- automatic variables in functions, tasks and blocks;
- a value that is all `x`.

Verilator's `PROCASSINIT` reports an initializer on a variable that a process also assigns. When it fires on the same signal as `netlist/initial-value`, a run with both engines shows one finding, from the netlist engine, with Verilator named under **Reported by**. `PROCASSINIT` does not see a value set in an `initial` block, which only `netlist/initial-value` reports.

### Runs that did not happen {#did-not-run}

Five more ids report that the rules did not run. Each carries the analysis-failed marker, so the headless binary exits `3` on it: a project that cannot be checked is never a clean one.

#### netlist/no-rules-enabled {#no-rules-enabled}

The engine was named on its own (`--engine netlist`, `enabledEngineIds`, or an organization's mandatory engines) and the project turns no rule on. Turn one on as [above](#turning-on).

#### netlist/unknown-rule {#unknown-rule}

`perEngineOptions.netlist.rules` names a rule the engine does not have, most often a typo, or is not a list of names at all (`"rules": "initial-value"` instead of `"rules": ["initial-value"]`). The message names the entry, or says the value must be a list, and lists the rules there are. No rule runs, so a mistake there is never a rule silently skipped.

#### netlist/unsupported-sources {#unsupported-sources}

The design includes VHDL. The rules read Verilog and SystemVerilog only, as the CDC engine does, and refuse to check a design they have only part of.

#### netlist/elaboration-failed {#elaboration-failed}

Yosys could not elaborate the design, or its netlist could not be read. The message carries Yosys's own error. A Yosys that cannot be started, or that times out, is reported as an engine failure instead, also exit `3`.

#### netlist/needs-slang-frontend {#needs-slang-frontend}

The design uses SystemVerilog packages and the Yosys in use has no yosys-slang, so its built-in reader stopped. Install a Yosys that includes yosys-slang, such as the OSS CAD Suite, and select it in `Settings → Engines → Yosys check`, or pass `--yosys-path`.
