# LintCrux for coding agents

LintCrux lints Verilog, SystemVerilog and VHDL with the engines a project
configures (Verilator, Verible, Slang, Yosys, GHDL, svlint, and LintCrux's own
structural CDC, FPGA constraint and netlist checks over PCF, LPF, CST, CCF,
SDC and XDC files, Liberty library checks over `.lib` files, and gate-level
netlist checks against those cells) and answers
from the command line or
over the Model Context Protocol. This file is for an agent, and for the person
who configures one: when to call LintCrux, how to read what it returns, and how
to cite it so a person can check the answer.

## Starting the server

```
lintcrux mcp --root <project directory>
```

The server speaks MCP over stdin and stdout. Every path a tool receives must be
inside `--root` (the working directory when omitted), and so must every
source, include directory, Liberty file, cell list and Verilator configuration file a
`.lintcrux` project names. A path outside it, a symbolic link that leads outside it, or a
network path is refused, and nothing is run. A project that hands an engine
raw flags (`extraOptions`) is refused too: run it from the command line. The
server writes nothing into the project and opens no listening socket.

Its only network traffic is a usage count: for each tool call, the tool's
name, its outcome and how long it took, never an argument, a path or a name
from your design. The count is sent only when usage sharing is on in the
LintCrux desktop app on that machine (**Send anonymous usage statistics**
under Settings > Privacy), and never when the `CI` environment variable is
set.

The engines are the ones on `PATH`. The server offers no way to name another
engine binary, to write an export or a baseline, or to tolerate a missing
engine: a person does those from the command line. The `checkrtl` engine is
a Yosys plugin that a person builds and names (`--checkrtl-plugin`, or
Settings > Engines > checkrtl in the desktop app), so over the server it does
not run unless a project names it, and then it is reported missing.

LintCrux Pro's command line, `lintcrux_pro`, serves the same three tools, with
the same inputs:

```
lintcrux_pro mcp --root <project directory> [--license-file <path>]
```

Under a Pro license its `lint` applies the project's managed waivers and the
Pro CDC analysis (clock-tree tracing, and the `cdc.yaml` beside the first
Verilog or SystemVerilog source), and its `waivers` lists
the managed waivers too. It reads the license again on every call: the
`--license-file` given, then the `LINTCRUX_LICENSE_FILE` variable, then the
organization's policy file. Below Pro it answers the free part and says what
it left out (see the warnings below).

Each tool is also a command, with the same inputs as flags and the same output
with `--json`:

```
lintcrux design.lintcrux --json
lintcrux top.sv fifo.sv --top top --json
lintcrux rule verilator/WIDTH --json
lintcrux waivers design.lintcrux --json
```

A tool's text is byte for byte what the command writes, so a script and an
agent read the same document.

## When to call it

- **Before you say that lint is clean.** Lint the project, and report the
  outcome and the counts the document gives.
- **After you change RTL.** Lint again and compare: a finding whose `baseline`
  is `new` is one the project's baseline does not already accept.
- **When a finding names a rule you do not know.** `rule` gives its default
  severity and the engine's page for it.
- **Before you argue that a finding does not matter.** `waivers` lists the
  waivers already in force and who set them.

## The three tools

| Tool | Returns | Limits |
|---|---|---|
| `lint` | Every engine's run, the counts by severity, and the findings: rule, severity, message, `file:line`, whether a waiver suppressed it, its baseline state | `limit`: default 100, at most 1000; `offset` for the next page |
| `rule` | A rule's default severity and the engine's help link, by the `engineId/ruleId` a finding gives | |
| `waivers` | The waivers in force: inline `lint_off` pragmas, the Verilator configuration files' `lint_off` lines, the baseline's frozen findings, and, from LintCrux Pro under a Pro license, the project's managed waivers with their reason, author and expiry | |

`lint` takes a `.lintcrux` `project`, or `files` (Verilog, SystemVerilog or
VHDL sources) with an optional `top`. `engines` runs only the engines named;
`params` sets top-level parameters as `NAME=VALUE`. `new_only` turns on the
baseline gate: findings that are not in the project's baseline make the
outcome `failed_gate`. The findings themselves are the same either way.

## Reading a document

Every answer is one JSON object with eight members, always present, in this
order:

| Member | Meaning |
|---|---|
| `schema_version` | `1` |
| `tool` | `{"name": "lintcrux", "version": ...}` |
| `command` | `lint`, `rule` or `waivers` |
| `outcome` | `completed` or `failed_gate` when there is an answer; otherwise `usage_error`, `input_error`, `engine_error` or (LintCrux Pro) `licence_error` |
| `engines` | Each engine that ran, with the version its binary reports |
| `design` | For a lint run: a fingerprint of the source files (`lintcrux-sources-sha256/1`), so two answers about the same sources can be told apart from answers about different ones |
| `body` | The answer, or `null` when there is none |
| `diagnostics` | Errors that say why there is no answer, and warnings that qualify one |

**The `outcome` is the authority.** The tool result's `isError` is true
exactly when there is no answer.

| Outcome | Exit code (`lint`) | Exit code (`rule`, `waivers`) | Means |
|---|---|---|---|
| `completed` | 0 | 0 | The engines ran and no gate fired |
| `failed_gate` | 1, 2 or 4 | | A gate fired: `--exit-code`, `new_only` (`--fail-on-new-violations`), or the organization's threshold |
| `usage_error` | 64 | 64 | A bad input or a path outside the root; nothing ran |
| `input_error` | 3, or 65 for an import | 65 | A project that cannot be read, or a source it lists is missing |
| `engine_error` | 3 | | An engine failed, timed out, was missing, or could not analyze the design |
| `licence_error` | 64 | 64 | LintCrux Pro only: the license file it was told to read cannot be read (`licence.unreadable`); nothing ran |

**An `engine_error` is never a clean result.** Its body still lists the
findings the other engines returned, and `engine_runs` says which engine did
not finish (`phase` `failed` or `unavailable`; `timed_out` when the watchdog
stopped it). Say that the run is incomplete, and name the engine; do not say
the design is lint clean.

**Warnings qualify an answer.** A `licence.withheld` warning means part of
the analysis needs LintCrux Pro and was left out of this answer, for example a
project's managed waivers or the Pro CDC analysis; the rest of the answer
stands. From LintCrux Pro, `licence.source` notes beside it say why the
license found did not admit it (expired, another product's, no license). A
`waivers.unreadable` warning in a `lint` answer from LintCrux Pro means the
project's managed waiver file could not be read, so none of its waivers was
applied and the findings they cover are counted; a `waivers.outside_root`
warning names a managed waiver whose file is outside the project root, which
applies only where that file sits at that path. A
`rule.not_catalogued` warning means the rule is not in LintCrux's rule
database, so its help link has not been checked.

**Findings.** `counts` and `total` cover every finding; `findings` is one page
of them, ordered by file, line and column. When `truncated` is true, ask again
with `offset` set to `offset + returned`; the next page comes from the same
run, without running the engines again, as long as no file changed. A finding
with `suppressed: true` is waived and is not counted by severity. `raw`
carries an engine's own facts, such as a CDC crossing's clock domains and
registers (`dst_register` is the flop the crossing lands in; a
`cdc/mixed-domain-logic` finding lists every source in `src_registers` and
`mixed_domains`, a `cdc/reconvergence` finding names the combined signals in
`signals`, and a `cdc/async-reset-from-logic` finding names the net on the
flop's asynchronous pin in `net` and what it is computed from in `sources`).
The CDC engine's strict mode (`perEngineOptions.cdc.strict` in the
project, `--cdc-strict` on the command line) adds `cdc/missing-async-reg`; a
person turns it on, not the agent. Held test pins (`testModePins` in the
project, `--test-mode` on the command line, or an SDC `set_case_analysis` on a
port) are constants to the CDC and checkrtl engines, so a reset synchronizer's
test bypass stops being reported; a person declares them, not the agent. A top-level input is a CDC source only when
it is asynchronous: declared (`perEngineOptions.cdc.asyncInputs`,
`--cdc-async-input`) or inferred because every flop that samples it is the
first stage of a synchronizer; its domain reads `async:<port>` in `src_domain`. Every other
input is treated as synchronous to the flops that sample it, and the
`cdc/summary` finding's `raw.inputs` says which was which. Declaring an input
is a person's decision about the design, not the agent's. When several engines report the same thing, the finding appears
once: `engineId` is the engine whose finding was kept, `raw.also_reported_by`
lists the others, and their locations are in `relatedLocations`. Counts,
`total` and paging count it once. Cite every engine that reported it.
A note with rule `svlint/parse-limitation` means svlint could not parse that
file, so svlint did not lint it, while the engines in `raw.parsed_by` parsed
it without a syntax error: a limit of svlint's parser, not a fault in the
design. `raw["svlint.original"]` keeps svlint's own rule, message, line and
column. An svlint `parse_error` that stays an error is a file no other engine
of the run parsed.
`signature` is the finding's identity across runs (the baseline's
fingerprint: rule, file and message, never the line). `baseline` is `new` or
`existing` against the project's baseline, and `null` when there is none. A
baseline set by an earlier release still matches a finding whose message has
since been reworded; that finding's `signature` is the one its current words
give. It also still matches a Yosys logic loop or latch that 2.0 placed at
`<yosys>` or `<module:name>` and 2.1 places at its source line, whose
`signature` changed with its file, and the Yosys check summary (`Found N
problems in 'check -assert'.`), which 2.0 reported as an error under
`yosys/found-problems-in-check` and 2.1 reports as a `yosys/check-summary`
note, whose `signature` changed with its rule.

**Liberty findings.** A project that lists Liberty files (`libertyFiles`, or
`libertyGroups` for several libraries) gets `liberty/...` findings, each at a
line of its own `.lib`: the cell, pin or attribute. Files in one group are the
corners of one library, and every corner is compared with the group's first
file; a cross-corner finding gives the first file's line in
`relatedLocations`, and `raw` names the `cell`, the `pin` and the
`liberty_group`. A `liberty/parse-failed` finding means a file could not be
read and its group was not compared, so the run is `engine_error`, never
clean. A project that names the `liberty` engine but lists no Liberty file
does not run it: no `liberty` row is a check that did not happen, not a pass.
What changed between two releases of a library is the command line's
`lintcrux liberty-diff <old> <new> --json`, which no tool serves; given two
directories it compares the Liberty files at their top level only, and two
directories with none there are `input_error`.

**Gate-level findings.** A project with Liberty files and a gate-level
netlist among its sources also gets `gatelevel/...` findings, one per cell
instance at the instance's netlist line, with the flattened instance path in
`raw.instance` (and `cell`, `pin`, `net`): a `dont_use` cell, an input tied
straight to a constant or to a supply net instead of through a tie cell, a
floating input. Only instances of Liberty cells are checked. A project's
`dontUseCellLists`, `tieCells` and `supplyNets` add to what the Liberty files
say. A `gatelevel/powered-netlist` or `gatelevel/elaboration-failed` finding
means the netlist was not checked (a netlist with power pins connected cannot
be read over Liberty cells, or RTL that Yosys cannot elaborate): the run is
`engine_error`, never clean. An input on an undriven wire and a net with
several drivers are the `yosys` engine's `yosys/undriven-wire` and
`yosys/multiple-drivers`, never a `gatelevel` finding, so they are reported
only when the run includes the `yosys` engine (the default selection does).

**Rules.** `rule` returns the rule's default severity and `help_uri`. For a
`cdc`, `constraints`, `netlist`, `liberty` or `gatelevel` rule, and for
`svlint/parse-limitation`, its
`description` is one sentence saying what the rule checks; for any other
engine it is empty, so read the engine's page at `help_uri`.

**Clock checks need an SDC or XDC.** With one listed among the project's
constraint files, the `constraints` engine also reports, at the RTL line of
the register or multiplexer: `constraints/no-clock` (no declared clock reaches
a register; the message names where its clock comes from),
`constraints/undriven-clock`, `constraints/clock-mux-in-fabric`,
`constraints/clock-mux-unclocked-input`, `constraints/clock-mux-unconstrained`
and `constraints/multiple-clocks`. A `constraints/clock-coverage-incomplete`
note means a constraint could not be resolved. When it is a clock source,
only the fabric multiplexer and the undriven clock were checked: no
`no-clock` finding then is not a pass. When it is a clock group or false
path, `multiple-clocks` and `clock-mux-unconstrained` were not checked, so
their absence is not a pass. Clocks an MMCM or PLL derives carry Vivado's
names (`clk_out1_clk_wiz_0`). When the checkrtl engine also runs, it
reads the project's `.sdc` files (not its `.xdc` files), and a clock both
engines find undeclared is shown once.

**Netlist rules are off by default.** A `netlist/...` finding appears only in a
project that turns the rule on (`perEngineOptions.netlist.rules` in its
`.lintcrux` file); no such finding in another project means the rule did not
run, not that the design passed it. `netlist/initial-value` reports a signal
that starts from an initial value rather than a reset; Verilator's
`PROCASSINIT` on the same signal is the same finding and is shown once.
`netlist/unreset-control` reports a flop with no reset whose value reaches a
control input (an enable, a reset, a multiplexer select, a memory enable),
at the block that writes it; `raw.control` names the control input and
`raw.path` the cells between. A flop it does not report may still reach a
control input that a flop with a reset decides out of reset (the qualified
case). checkrtl's `xctrl` on the same register is the same finding and is
shown once.

`netlist/strobe-from-logic` reports a signal named as a tick, strobe or clock
enable (`perEngineOptions.netlist.strobeNames`) that logic drives rather than
a flop, a constant or an input; `netlist/enable-from-logic` reports a net
driven by logic that is the enable of at least
`perEngineOptions.netlist.enableFanOut` registers (4 by default), whatever
its name, unless it only combines flops, constants and inputs (`tick_q & run`
at the point of use). A counter tick, a compare of a counter (a register that
steps itself by a constant) with a constant, alone or ANDed with flops and
inputs (`run & (cnt == 7)`), is reported from 2 registers whatever
`enableFanOut` says; `raw.counter_tick` is true for it. Each sits at the
driving cell's line and gives the driver and the fan-out in `raw` (`driver`,
`fan_out`, `enable_registers`). Neither says the
design fails timing; each says where a flop would take logic out of a shared
path. A setting an enabled rule cannot use is `netlist/invalid-option`, an
analysis failure.


`netlist/iob-flop` reports a top-level data pin that does not reach, or come
straight from, a flop the I/O tile can hold; `raw.reason` says which case
and `raw.port` names the pin. `netlist/sync-in-srl` reports synchronizer
flops that synthesis packed into a shift-register LUT; `raw.stages` names
them as the design before mapping did, and `raw.tieBack` says how the LUT
was matched to them (`output`, `input` or `source`; `none` when synthesis
kept no name, and the stages are the synchronizer flops that are no longer
flops and that no other LUT accounts for). It synthesizes the design, so it
runs only with `perEngineOptions.netlist.targetFamily` set (`"xilinx"`);
without it the run reports `netlist/needs-target-family` instead.

Both rules keep a vendor primitive the sources do not define (`ODDR`,
`IBUFDS`, `FDRE`) as a cell of its own type. Read with yosys-slang, which
refuses an unknown module, the run first reads Yosys's Xilinx black boxes for
the DDR, differential-buffer and clocking primitives and declarations of the
`FD*` flops and of `IBUF`, `IBUFG`, `OBUF`, `OBUFT`, `IOBUF`, `BUFG`,
`BUFGCTRL` and `BUFHCE` (which that library lacks); other
primitives instantiated by hand without a definition still stop a slang read,
with slang's `unknown module` message as a `netlist/elaboration-failed`
finding.

**Waivers.** Each waiver gives its `kind`, the `rule`, its `scope` (where it is
written, as `file:line`) and a `pattern`: the lines an inline pragma covers,
the `lint_off` directive as written, or, for a baseline entry, the message of
the finding it accepts. A `managed` waiver's `scope` is the first line it
covers and its `pattern` the lines (`lines 12-14`), or `scope` is `null` and
`pattern` names the file when it covers the whole file; `expired: true` means
it no longer suppresses anything.

The schemas of every body are in this repository under `spec/mcp/schemas/`,
with a golden document for every outcome each tool can produce under
`spec/mcp/goldens/`.

## Citing

**Cite every finding as `file:line`,** from its `location`, which every agent
host, terminal and editor makes clickable. Give the rule as the finding names
it (`verilator/WIDTH`) and its severity. Report what the document says: every
finding is an engine's, or LintCrux's own CDC, constraint, netlist or
Liberty check's, and LintCrux adds no verdict of its own.

## Never

- Never edit a waiver, a `lint_off` pragma, a Verilator configuration file or
  the baseline to make a run clean. A waiver is a person's decision, and none
  of the tools writes one.
- Never report an `engine_error` as a clean run, or a page of findings as all
  of them.
