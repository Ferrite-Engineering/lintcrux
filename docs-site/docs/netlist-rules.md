# Netlist rules

From LintCrux 2.1, the `netlist` engine runs LintCrux's own rules over the netlist Yosys elaborates from your design. Every netlist rule is off until a project turns it on: a project that turns none on runs the engine not at all, so it adds no run, no row in the run status and no Yosys requirement. The findings are ordinary violations: they land in the same table as your Verilator and Verible findings, sit on the source line the rule names (a declaration, the block that writes a register, or the logic that drives a signal), and filter, waive, baseline and export to SARIF the same way. The engine is Open core.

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
| [`netlist/unreset-control`](#unreset-control) | Warning | The block that writes each register with no reset whose value reaches a control input |
| [`netlist/strobe-from-logic`](#strobe-from-logic) | Warning | The logic that drives a tick, strobe or clock enable, found by name |
| [`netlist/enable-from-logic`](#enable-from-logic) | Warning | The logic that drives a shared enable, found by structure |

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

### netlist/unreset-control {#unreset-control}

A flip-flop with no reset whose value reaches a control input through combinational logic:

```systemverilog
assign stall = vld & we & ~rdy;
always_ff @(posedge clk) if (!stall) vld <= nxt;   // no reset: X forever
```

Out of reset `vld` holds X, so `stall`, its own enable, is X as well, and `vld` may never load a value. A 4-state simulator (Icarus, XSIM) can lock up on it; a 2-state one (Verilator) starts it at 0 and hides it.

The control inputs are a flip-flop's enable, synchronous reset, asynchronous reset, set and clear (its own included), the select of a multiplexer (an `if` or a `case` that picks a value), and a memory port's enable. A flip-flop that only feeds data (a pipeline register, the data input of another register) is not reported.

**What counts as a reset.** An asynchronous reset or set always does. A synchronous clear (`if (x) q <= '0;`) does only when a net whose name says reset drives it: a word `rst` or `reset`, alone or with a short prefix or suffix (`rst`, `rst_n`, `arst`, `srst`, `nreset`, `presetn`, `rst_ni`, `sys_rst`). A clear driven by anything else (`clr`, `flush`, or `rst | clr`) is logic: the register is X until the first clear, and is reported. An initializer (`logic q = 1'b0;`) is not a reset; [`netlist/initial-value`](#initial-value) reports it.

**The qualified case.** A control input that a flip-flop with a reset decides out of reset is not reported. In this module `data` has no reset and its bit 0 feeds `load`, but `vld` resets to 0, so `~vld` makes `load` equal `d_vld` from reset on, whatever `data` holds:

```systemverilog
wire load = d_vld & (~vld | (rdy & ~data[0]));
always_ff @(posedge clk or posedge rst)
  if (rst) vld <= 1'b0; else if (load) vld <= 1'b1; else if (rdy) vld <= 1'b0;
always_ff @(posedge clk) if (load) data <= d;
```

Without the `~vld` term, `load` depends on `data[0]` whatever `vld` holds, and `data` is reported. LintCrux decides this by constant propagation: it sets every flip-flop that has a reset to its reset value, takes the register being checked as unknown, and works out whether the control input still depends on it. It evaluates gates, reductions, equality and multiplexers; other logic (an adder, a shift) counts as depending on the register whenever one of its inputs does. The walk back from a control input stops after 32 cells, and a value past that, or on a combinational loop, counts as depending on it too, so the limit can only keep a finding, never hide one. The check is about the state straight out of reset: it does not follow the design through later cycles.

One finding per register, at the block that writes it, naming the first control input it reaches and that input's file and line, and how many others there are. The finding's `path` lists the cells between, for a tool reading the SARIF or `--json` output. LintCrux reads the netlist after `flatten; opt_expr; opt_clean; opt_dff`, so a register that holds its value unless enabled has a real enable for the rule to find.

checkrtl's `xctrl` rule, when it is configured and turned on, reports the same kind of register. A run with both shows one finding per register of the top module, from the netlist engine, with checkrtl named under **Reported by**. checkrtl does not recognise the qualified case, so a register it reports that this rule does not stays a checkrtl finding.

### netlist/strobe-from-logic {#strobe-from-logic}

A tick, strobe or clock enable that logic drives, not a flop:

```systemverilog
logic [3:0] cnt;
logic       tick_ok, tick_bad;
always_ff @(posedge clk) begin
  cnt     <= (cnt == 4'd9) ? '0 : cnt + 4'd1;
  tick_ok <= (cnt == 4'd8);                    // pass: a flop, one count early
end
assign tick_bad = (cnt == 4'd9);               // reported: a compare
always_ff @(posedge clk) if (tick_ok & run) a <= a + 1'b1;  // pass: logic at use
always_ff @(posedge clk) if (tick_bad) b <= b + 1'b1;
```

A shared enable fans out to many flip-flops, and a compare in its place sits in the path of every one of them. A flop costs nothing (compute it one count early), cuts the compare out of those paths, and does not glitch, which a clock-domain crossing needs.

The rule finds these signals by name. A signal passes when every bit of it is a flip-flop's output, a constant or an input of the top module; otherwise it is reported once, at the line of the logic that drives it, with its declaration as a related location. The message names the signal, what drives it (a compare, a multiplexer, other logic, with the Yosys cell type) and its fan-out: the cell inputs that read it, among them the enables of how many registers and flip-flops. Logic at the point of use, such as `if (tick_ok & run)`, has no name and is never checked.

The names are a project setting, `perEngineOptions.netlist.strobeNames`, a list of patterns matched against the last part of a signal's name (`tick` in `u_uart.tick`), ignoring case:

- a pattern with `*` or `?` is matched against the whole name: `strobe*` matches `strobe` and `strobe_54`, `*_ce` matches `mul_ce`;
- a pattern without them is a word, matched against the parts of the name between underscores: `tick` matches `tick`, `tick_1us`, `btn_tick` and `tick_bad` but not `ticker`, and `clk_en` matches `core_clk_en`.

A name with a counting part, `cnt`, `count`, `counter` or `ticks`, is never a strobe: `tick_cnt` counts ticks. Without the setting the patterns are `tick`, `*_tick`, `strobe*`, `*_stb`, `*_ce` and `clk_en`. Set it in the project file or in the **Signal names** field under the rule's switch in `Settings → Engines → Rules off by default`:

```json
"perEngineOptions": { "netlist": { "rules": ["strobe-from-logic"], "strobeNames": ["tick", "*_stb", "pulse"] } }
```

The rule reads the design after Yosys flattens it, so a module instantiated twice is checked in both instances; the same line in several instances is one finding that counts them.

### netlist/enable-from-logic {#enable-from-logic}

The same problem found by structure, whatever the signal is called. Yosys turns `if (en) q <= d;` into a flip-flop with an enable pin. The rule counts, for each net that reaches enable pins, the registers it enables, and reports a net driven by logic, not by a flop, a constant or an input, that is the enable of at least the threshold:

```json
"perEngineOptions": { "netlist": { "rules": ["enable-from-logic"], "enableFanOut": 4 } }
```

`enableFanOut` is a whole number of 1 or more, 4 when absent, and can also be set in the **Fan-out threshold** field under the rule's switch. It counts registers, not flip-flops: a 32-bit register written behind its own address decode is one register, logic at the point of use, and not a shared enable.

Logic at the point of use that combines only flops, constants and inputs is never reported, however many registers it enables: an AND of such signals, each of them inverted or not, such as `if (tick_q & run)` or `if (tick_q && run && !stall)` with `tick_q` a flop. One always block can update many registers under such a condition; the tick in it already comes from a flop. A compare anywhere in the condition, as in `if ((cnt == 9) & run)`, is the tick computed by logic, and that net is reported once it reaches the threshold.

Some shared enables are logic by design: a pipeline stall, or a handshake whose `valid` or `ready` is itself computed by logic. Raise the threshold, or waive the finding, where that is what the design means. The default of 4 is a starting point: on a RISC-V core whose enables are stalls and handshakes, it reports the two widest.

A finding sits at the line of the logic that drives the net and names the net when the design gave it a name, what drives it, the registers and flip-flops it enables, and the threshold. With both rules on, a named strobe that is also a wide shared enable is reported once by each.

### Runs that did not happen {#did-not-run}

Six more ids report that the rules did not run. Each carries the analysis-failed marker, so the headless binary exits `3` on it: a project that cannot be checked is never a clean one.

#### netlist/no-rules-enabled {#no-rules-enabled}

The engine was named on its own (`--engine netlist`, `enabledEngineIds`, or an organization's mandatory engines) and the project turns no rule on. Turn one on as [above](#turning-on).

#### netlist/unknown-rule {#unknown-rule}

`perEngineOptions.netlist.rules` names a rule the engine does not have, most often a typo, or is not a list of names at all (`"rules": "initial-value"` instead of `"rules": ["initial-value"]`). The message names the entry, or says the value must be a list, and lists the rules there are. No rule runs, so a mistake there is never a rule silently skipped.

#### netlist/invalid-option {#invalid-option}

A setting an enabled rule reads has a value it cannot use: `strobeNames` that is not a list of patterns or names none, or an `enableFanOut` that is not a whole number of 1 or more. The message names the setting and its value. A setting for a rule that is off is not checked.

#### netlist/unsupported-sources {#unsupported-sources}

The design includes VHDL. The rules read Verilog and SystemVerilog only, as the CDC engine does, and refuse to check a design they have only part of.

#### netlist/elaboration-failed {#elaboration-failed}

Yosys could not elaborate the design, or its netlist could not be read. The message carries Yosys's own error. A Yosys that cannot be started, or that times out, is reported as an engine failure instead, also exit `3`.

#### netlist/needs-slang-frontend {#needs-slang-frontend}

The design uses SystemVerilog packages and the Yosys in use has no yosys-slang, so its built-in reader stopped. Install a Yosys that includes yosys-slang, such as the OSS CAD Suite, and select it in `Settings → Engines → Yosys check`, or pass `--yosys-path`.
