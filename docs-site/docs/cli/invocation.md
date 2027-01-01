# CLI invocation

LintCrux ships **two** command-line front doors, and the distinction
matters:

- **`lintcrux` (the headless binary)**: built from `bin/lintcrux.dart`.
  Runs the engines, writes an export, exits with a meaningful code. No
  window, no display server. This is what you put in a pipeline.
- **The desktop app's command line**: every invocation other than
  `--help`, `--version`, a malformed command line (exit `64`) and a
  failed `--import-filelist` / `--import-edam` (exit `65`) opens the GUI.
  Those four print their output and end the process with that code
  (`0` for `--help` and `--version`).

Both share one argument parser, so they accept the same flags and
reject the same typos. The desktop app acts only on `.lintcrux` and
`<design>.crux-project` positionals, `--top`, the `--<engine>-path` overrides, the two import
flags, `--workspace` and `--session`, plus two launch-recovery flags of
its own: `--no-restore` (skip reopening the previous tabs this once)
and `--reset` (clear saved workspace and session state). The run,
export and gate flags below are headless-only. This page documents the
headless binary; see the
[CI integration cookbook](../cookbook/ci-integration.md) for a worked
pipeline.

```
lintcrux [options] [path...]
```

## Building the headless binary

Prebuilt archives ship with each desktop release: see
[Getting the binary](../cookbook/ci-integration.md#getting-the-binary).
To build from source, use the `dart` that comes with the Flutter SDK
(the package's dependency graph includes Flutter, so a standalone Dart
SDK cannot resolve it) and initialize the `crux-shared` submodule first:

```bash
git submodule update --init --recursive
flutter pub get
dart build cli -t bin/lintcrux.dart -o build/cli
# or, equivalently, with the smoke test attached:
tool/build_cli.sh
```

The executable lands at `build/cli/bundle/bin/lintcrux` and runs
standalone: nothing else from the bundle is needed. Copy it onto your
`PATH`.

!!! note "Why `dart build cli` and not `dart compile exe`"
    `dart compile` refuses to run when any package in the resolution
    declares a native build hook, and `objective_c` does: pulled in
    transitively by `path_provider_foundation`, a Flutter plugin the
    *desktop app* needs and the CLI never touches. `dart build cli` is
    the supported replacement.

## Positional arguments

Two input shapes, and they do not mix:

- **A `.lintcrux` project file.** Exactly one per invocation. Relative
  `sourceFiles` and `includePaths` resolve against the *project file's
  own directory*, so `lintcrux rtl/design.lintcrux` works from any
  working directory. A relative `rootPath` in the file is ignored in
  favor of that directory.
- **One or more HDL source files** (`.v`, `.vh`, `.sv`, `.svh`, `.vhd`,
  `.vhdl`). An ad-hoc project is built around them, rooted at their
  common ancestor, with the language inferred from the extensions and
  the top module taken from `--top`.

A positional that is neither is **reported as an error**, never
silently ignored. `lintcrux typo.sv` exits `64` rather than reporting a
clean run over zero files.

## Options

| Flag | Description |
| --- | --- |
| `--top <module>` | Top module / entity. Sets it for an ad-hoc source-file run; overrides the project file's `topModule` when a project is loaded. |
| `--param <NAME=VALUE>` | From 1.2: set a top-level parameter for this run (repeatable), on top of the project file's [`parameters`](../reference/project-file.md#parameters). Passed to Verilator and Slang as `-G` and to the Yosys-based engines as `hierarchy -chparam`, which needs a top module. A malformed value is a usage error (`64`). See [Lint every configuration of a parameterized core](../cookbook-parameterised-core.md). |
| `--engine <id>` | Run only this engine. Repeatable. One of `verilator`, `verible`, `slang`, `yosys`, `ghdl`, `svlint`, `cdc`, from 1.2 `constraints`, from 2.1 `checkrtl` (which also needs `--checkrtl-plugin` or a plugin set in `Settings → Engines`), from 2.1 `netlist`, and from 2.1 `liberty` and `gatelevel`. `--engine netlist` runs the [netlist rules](../netlist-rules.md) the project turns on; with none on, the run exits `3`. Overrides the project's `enabledEngineIds` for this invocation: the usual shape for a CI image that installs one engine. |
| `--constraints <file>` | From 1.2. Check this FPGA constraint file against the design; the extension picks the format. Pin files (`.pcf`, `.lpf`, `.cst`, and from 2.1 `.ccf`) are checked against the top module's ports; from 2.1, SDC and XDC files have their object queries checked against the design, get one summary of ports with no I/O delay, and turn on the combinational loop check. Repeatable, and added to the project's own `constraintFiles`. Needs a top module: a run with none exits `3`, it is never clean. An extension that is none of the six, or a path that does not exist, is a usage error. See [Pin constraints](../pin-constraints.md). |
| `--liberty <file>` | From 2.1. Check this Liberty file (`.lib`, `.lib.gz`, `.liberty`, `.liberty.gz`) as one corner of the library group `default`. Repeatable, in order: the first is the reference corner. Added to the project's own `libertyFiles`. With no project or source file, the run checks the Liberty files alone. Another extension, or a path that does not exist, is a usage error. See [Liberty libraries](../liberty.md). |
| `--liberty-group <name>=<file>` | From 2.1. Add this Liberty file as a corner of the library group `name`; files with one name form one library, in order. Repeatable. Groups are checked separately. Adds to the project's `libertyGroups` entry of that name. |
| `--dont-use-list <file>` | From 2.1. Report every instance of a cell this file names, as the `gatelevel` engine reports a Liberty `dont_use` cell: one name or `*` / `?` pattern per line, `#` comments. Repeatable, and added to the project's `dontUseCellLists`. A path that does not exist is a usage error. See [Gate-level netlists](../gate-level.md#inputs). |
| `--tie-cell <cell>` | From 2.1. Treat this cell (or pattern) as a tie cell in the `gatelevel` engine. Repeatable, and added to the project's `tieCells`. |
| `--supply-net <net>` | From 2.1. Treat this net (or pattern) as a supply net in the `gatelevel` engine, besides every Liberty `pg_pin` name. Repeatable, and added to the project's `supplyNets`. |
| `--cdc-strict` | From 2.1. Run the `cdc` engine in strict mode for this run: every synchronizer stage must carry `ASYNC_REG` (`cdc/missing-async-reg`), and an inverter before a synchronizer is an error. The same as `perEngineOptions.cdc.strict` in the project file. See [Strict mode](../cdc.md#strict). |
| `--test-mode <PORT[=0\|1]>` | From 2.1. Hold this input port at a constant for this run (repeatable; `--test-mode test_mode` holds it at 1), on top of the project file's [`testModePins`](../reference/project-file.md#test-mode-pins) and any SDC `set_case_analysis` on a port. The `cdc` engine treats it as a constant, so a reset synchronizer with a test bypass is not reported as `cdc/async-reset-from-logic`, and the `checkrtl` engine is passed it as `-testmode`. A name that is not a port name, or a value other than 0 or 1, is a usage error (`64`). See [Held test pins](../cdc.md#held-test-pins). |
| `--cdc-async-input <port>` | From 2.1. Repeatable. Treat this top-level input as asynchronous in the `cdc` engine for this run (`*` and `?` match as in a glob, so `"*"` names every input). Added to `perEngineOptions.cdc.asyncInputs` in the project file; if that value is not a list, a `cdc/analysis-note` says it was ignored and the names given here still count. See [Top-level inputs](../cdc.md#inputs). |
| `--config <path>`, `-c` | Overlay a partial `.lintcrux` document (JSON) on the loaded project. Only the keys present are replaced. See [Config overlay](#config-overlay). |
| `--export <format>` | Write the violations in this format to `--out`. One of `sarif`, `json`, `csv`, `html`. Requires `--out`. |
| `--out <path>`, `-o` | Destination for `--export`. Parent directories are created. |
| `--sarif <out.sarif>` | Shorthand for `--export sarif --out <path>`. |
| `--relative-to <dir>` | From 1.2: the directory the file paths in a JSON, CSV or HTML export are written relative to. Defaults to the project root. A path outside it stays absolute. SARIF uses `--sarif-root`. |
| `--sarif-root <dir>` | The directory SARIF paths are written relative to and declared as `%SRCROOT%`. Defaults to the nearest enclosing git repository root of the project, else the project root. GitHub code scanning resolves paths against the repository root, so set this only when the checkout root is not the git root. |
| `--baseline <path>` | Baseline file for `--fail-on-new-violations`, and the file `lintcrux baseline set` writes. Defaults to `.lintcrux-baseline.json` in the project root. |
| `--author <name>` | For `lintcrux baseline set`: the name recorded in the baseline file's `createdBy`. Left out by default, because the file is committed and shared. |
| `--exit-code` | Exit `1` when any non-suppressed violation remains. |
| `--fail-on-new-violations` | Exit `2` when a violation is absent from the baseline. Pre-existing findings do not fail the build. Composes with `--exit-code`. |
| `--allow-missing-engines` | Treat an engine whose binary cannot be found as skipped rather than as a run failure. Off by default: see [Missing engines](#missing-engines). |
| `--json` | From 2.0. Write the findings to stdout as one JSON document instead of the listing: the outcome, every engine that ran, the counts and the findings with absolute paths. The exit codes are unchanged. Does not combine with `--export` or `--sarif`: the pair is a usage error (`64`), so run the export as a separate invocation. See [JSON output](#json-output). |
| `--limit <n>` | From 2.0, with `--json` only. List at most `n` findings, from `0` to `1000`; the default is `100`. The counts and the total still cover every finding. Without `--json` it is a usage error (`64`), as is a value that is not a whole number in range. |
| `--offset <n>` | From 2.0, with `--json` only. List findings from the `n`th, counting from `0`. Without `--json`, or with a value that is not a whole number of `0` or more, it is a usage error (`64`). |
| `--quiet`, `-q` | Suppress the per-violation listing; print only the summary. Exit codes are unaffected. |
| `--engine-timeout <seconds>` | Wall-clock budget per engine; an engine still running when it runs out is killed and the run exits `3`. Default `300`. Raise it for a Yosys-based engine (`yosys`, `cdc`) flattening a full SoC, which can reasonably take longer than five minutes. From LintCrux 1.2, without this option the engines that elaborate with Yosys (`yosys`, `cdc`, `constraints`, and from 2.1 `netlist`, `checkrtl` and `gatelevel`) are allowed time in proportion to the size of their sources, never less than `300` seconds (see [The Yosys time limit](../projects-and-engines.md#yosys-time-limit)); given, it applies to every engine. A value that is not a positive whole number is a usage error. |
| `--import-filelist <rtl.f>` | Convert a Vivado-style `.f` filelist into a `.lintcrux` project, print the emitted path, then lint it. Recursive `-f` includes, `+incdir+`, `+define+` and env-var expansion are honored. |
| `--import-edam <design.eda.yml>` | Convert a FuseSoC/Edalize EDAM file into a `.lintcrux` project, print the emitted path, then lint it. Generate the EDAM with `fusesoc run --target=lint --setup <core>`; the file lands in FuseSoC's `build/<name>/<flow>/` directory. Sources, include dirs, defines, toplevel, per-file language, Verilator options and `.vlt` waivers are honored; per-file core provenance is recorded. Non-fatal reader warnings go to stderr. |
| `--verilator-path <path>` | Override the Verilator binary for this run. Same for `--verible-path`, `--slang-path`, `--yosys-path`, `--ghdl-path`, `--svlint-path`. `--yosys-path` sets the binary for the `yosys` and `cdc` engines, from 1.2 the `constraints` engine, from 2.1 the Yosys the `checkrtl` plugin is loaded into, and from 2.1 the `netlist` engine; there is no `--cdc-path`. |
| `--checkrtl-plugin <checkrtl.so>` | From 2.1. The checkrtl Yosys plugin for this run only, as `Settings → Engines → checkrtl` sets it. The plugin runs only in the Yosys it was built for (0.71 or later): point `--yosys-path` at that Yosys. Without a plugin the `checkrtl` engine is off; with `--engine checkrtl` and no plugin, or a plugin file that does not exist, the run exits `3`. See [checkrtl](../projects-and-engines.md#checkrtl). |
| `--workspace <file>` | *Desktop only.* Open a saved multi-tab workspace. |
| `--session <file>` | *Desktop only.* Apply UI state from a session file. |
| `--reset-telemetry-consent` | Testing aid: forget this installation's usage-statistics answer so the first-launch disclosure appears again. Acted on by the desktop app; the headless binary ignores it. |
| `--reset-eula` | Testing aid: forget this installation's acceptance of the End User License Agreement so the agreement is presented again on this launch. Acted on by the desktop app; the headless binary ignores it. |
| `--help`, `-h` | Print the usage block and exit `0`. |
| `--version` | Print the version string and exit `0`. |

## JSON output

`--json` makes stdout carry one JSON document and nothing else; notes and
errors still go to stderr. It is the document `lintcrux mcp` returns to an
agent, so a script and an agent read the same answer. The exit code is
whatever the same run would have produced without `--json`: the
[exit codes](#exit-codes) below apply unchanged, and `--json` never turns a
failing run into `0`.

```bash
lintcrux project.lintcrux --json --exit-code
lintcrux project.lintcrux --json --limit 50 --offset 50
```

`--limit` and `--offset` page the list of findings. The counts and the total
describe every finding, whatever page is shown, and each document says when
the list was cut short. Because `--json` already uses stdout, it cannot be
combined with `--export` or `--sarif`: run the export as its own
invocation, as the [CI cookbook](../cookbook/ci-integration.md) does.

## Subcommands

From 2.0 the headless binary answers four subcommands before it reads the
rest of the command line, and from 2.1 a fifth, `liberty-diff`. `rule` and
`waivers` are the command-line form of a tool the [MCP server](#lintcrux-mcp)
offers, with the same inputs and the same output; `baseline` writes the
baseline file and `liberty-diff` compares two Liberty libraries, and neither
is offered to an agent. `lintcrux <command> --help` prints that command's usage.

### `lintcrux rule`

```
lintcrux rule <engine>/<rule> [--json]
```

Describes one rule by the `engine/rule` id a finding gives, for example
`verilator/WIDTH`: its default severity and the engine's help link. Without
`--json` it prints those as plain lines. The rule's description is empty in
this version, so read the engine's own page at the help link for what the
rule checks. A rule that LintCrux's rule databases do not list is answered
with no default severity and a `rule.not_catalogued` warning.

### `lintcrux waivers`

```
lintcrux waivers <project.lintcrux> [--json]
```

Lists the waivers in force for a project, and changes nothing. It reports
inline `lint_off` pragmas, the `lint_off` lines of the project's Verilator
configuration files, and the findings the project's baseline accepts. Each
entry gives its kind, the rule, where it is written (`file:line`) and a
pattern. No engine runs. A project with managed waivers
(`.lintcrux-waivers.json`) needs LintCrux Pro to read them: the open-core
binary says so in a `licence.withheld` warning and leaves them out.

### `lintcrux baseline`

```
lintcrux baseline set [options] <project>
lintcrux baseline clear [options] <project>
```

`baseline set` runs the lint as the plain command line does, with the same
options, and freezes every finding no waiver or pragma suppresses into the
baseline file `--fail-on-new-violations` reads: `.lintcrux-baseline.json`
in the project root, or `--baseline <path>`. It prints
`lintcrux: froze N violation(s) into <path>` and exits `0`, also when it
froze findings, because that is what it was asked to do. A run that did not
work (exit `3`, `64` or `65`) writes nothing, leaves an existing baseline
as it was, and exits with its own code. The file is meant to be committed, so it records no machine path and no user name: `projectPath` is relative to the file, each frozen file is relative to the project root, and `createdBy` is written only when you pass `--author <name>`. A baseline written on one machine gates identically when checked out on another, and a file written by an earlier release still reads. `baseline clear` deletes the file
and exits `0`, also when there was none. Neither needs a license, and
neither accepts `--json`. See [Baselines](#baselines).

### `lintcrux liberty-diff`

```
lintcrux liberty-diff <old> <new> [--json] [--fail-on-change]
```

From 2.1. Lists what changed between two releases of a Liberty library: two
files, or two directories whose Liberty files are paired by file name (only
the top level of each directory is searched; a file with no partner is
reported). Units come first, then cells removed and
added, then for each cell in both its pins, `pg_pin`s, functions (compared by
truth table, so `!A` and `A'` are the same), `dont_use`, area (as written)
and leakage (in watts, after each file's `leakage_power_unit`). It exits `0`
whether or not anything changed, `1` with `--fail-on-change` when something
did, `65` when a file cannot be read or neither directory holds a Liberty
file at its top level, and `64` for a usage error. No MCP tool
serves it. See [Liberty libraries](../liberty.md#liberty-diff).

### `lintcrux mcp`

```
lintcrux mcp [--root <dir>]
```

Serves LintCrux to an agent as Model Context Protocol tools (`lint`, `rule`
and `waivers`) over stdin and stdout. Every path a tool receives, and every
source, include directory and configuration file a project names, must be
inside `--root`; it defaults to the working directory. A path outside it, or
a project that hands an engine raw flags (`extraOptions`), is refused and
nothing runs. The server writes nothing into the project and opens no
listening socket. It calls no language model and never decides a verdict
itself: every finding is an engine's, or LintCrux's own CDC and
pin-constraint check's.

Its only network traffic is a usage count: for each tool call, the tool's
name, its outcome and how long it took, never an argument, a path or a name
from your design. The count is sent only when usage sharing is on in the
LintCrux desktop app on that machine
(`Settings → Privacy → Send anonymous usage statistics`), and never when the
`CI` environment variable is set.

A separate agent page, written for the person who configures an agent and
for the agent itself, covers how to register the server and how to read a
document. This page is the command-line reference only.

### Exit codes of `rule` and `waivers`

The two subcommands use the suite's shared exit codes, a subset of the table
below. They run no engine, so `1`, `2`, `3` and `4` never occur.

| Outcome | Exit code | Means |
| --- | --- | --- |
| completed | `0` | The answer was produced. |
| usage error | `64` | A bad flag, the wrong number of operands, or a malformed rule id. |
| input error | `65` | The project could not be read, or the engine named in a rule id is not one LintCrux has. |

With `--json` the same outcome is the `outcome` member of the document.

## Exit codes

This is the part a pipeline depends on, so it is spelled out in full.

| Code | Label | Meaning |
| --- | --- | --- |
| `0` | `clean` | Nothing to report, **or** findings present that no gate failed on: no gate was requested, every finding is in the baseline, or the count is within the organization's ceiling. |
| `1` | `violations` | `--exit-code` was passed and at least one non-suppressed violation remains. |
| `2` | `new-violations` | `--fail-on-new-violations` was passed and at least one violation is absent from the baseline. |
| `3` | `run-failed` | An engine failed, timed out, was canceled, or was unavailable (an engine the organization's policy mandates is unavailable whatever `--allow-missing-engines` says; `lintcrux_pro` only); an engine ran but reported that it could not analyze the design (CDC's `cdc/elaboration-failed` and `cdc/unsupported-sources`, from 1.2 `cdc/needs-slang-frontend` and the Yosys engine's `yosys/frontend-failed`, and from 1.2 the `constraints/no-top-module`, `constraints/unsupported-sources`, `constraints/elaboration-failed` and `constraints/constraint-file-unreadable` of the pin-constraint check, from 2.1 the `checkrtl/elaboration-failed`, `checkrtl/unsupported-sources` and `checkrtl/bad-option` of the checkrtl engine, and from 2.1 the [netlist rules'](../netlist-rules.md#did-not-run) `netlist/no-rules-enabled`, `netlist/unknown-rule`, `netlist/invalid-option`, `netlist/unsupported-sources`, `netlist/elaboration-failed`, `netlist/needs-slang-frontend` and `netlist/needs-target-family`); no engine had a compatible source file; the project file named on the command line could not be loaded (unparseable, no source files, or a listed source file missing); the `--config` overlay was malformed; the baseline was corrupt; or the export could not be written. From 1.2, a run that ends with this code writes no export (see [Exports & CI](../exports-and-ci.md#exports)). |
| `4` | `over-threshold` | Never returned by the open-core binary. The Pro/Enterprise `lintcrux_pro` binary returns it when an organization's signed policy file sets a violation ceiling and the run exceeds it. |
| `64` | `usage-error` | Bad flag, `--export` without `--out`, an unknown `--engine` id, no positional argument, an unusable positional argument, or a project or source path that does not exist. |
| `65` | `data-error` | `--import-filelist` could not read or convert the filelist, or `--import-edam` could not read or convert the EDAM file. |
| `130` | – | **Canceled.** `SIGINT`, reported as `128 + 2` the way a shell expects. Ctrl+C, and what a CI runner sends on a canceled job. Any engine process still running is reaped first. |
| `143` | – | **Terminated.** `SIGTERM`, reported as `128 + 15`. A runner timeout or a scheduler kill. Same reaping. |

`130` and `143` carry no label on the summary line, because a signaled run is
stopped rather than finished: there is no result to summarize. A pipeline that
branches on the code must handle them explicitly: a catch-all that reads
"usage error" turns every canceled job into a hunt for a typo. See the
[CI cookbook](../cookbook/ci-integration.md#the-exit-code-contract).

!!! note "A refused policy file is said out loud, and yields no threshold"

    `4` needs a threshold, and a threshold comes from the organization's signed
    `.crux-policy.json`. If that file is found and **refused** (a bad
    signature, an unsigned file reached through `CRUX_POLICY`, a signed file on
    a machine with no organization public key installed, or a world-writable
    well-known path) `lintcrux_pro` prints one line on stderr and applies no
    threshold:

    ```
    lintcrux: the organization policy file was refused (reason=noPublicKey key=none); no ciGateThreshold, mandatoryEngines or ruleSeverityOverrides applies to this run.
    ```

    `reason` is the refusal (`badSignature`, `untrustedUnsigned`,
    `malformedSignature`, `noPublicKey`, `insecurePath`) and `key` is what the
    loader found when it looked for `crux-policy.pub` (`none`, `configured`,
    `malformed`, `unreadable`, `insecure`). Before this line existed, a signed
    file on a runner with no key installed produced no threshold and no output,
    which from the pipeline's side looked exactly like a threshold nobody had
    set. Full reference: [the policy file reference](https://edacrux.app/policy-reference#failures).

Three properties are worth knowing:

**A bare run is a report, not a gate.** `lintcrux project.lintcrux` exits
`0` even with violations. You opt into failing with `--exit-code` or
`--fail-on-new-violations`.

**"Findings" and "broken" are different codes.** `verible-verilog-lint`
exits `1` *because* it found violations, which makes a non-zero exit
carry no information. LintCrux separates them: `1`/`2` mean your RTL has
findings, `3` means the linter did not work and whatever count it
printed is a partial result.

**Run failure outranks everything.** A run where one engine died and
another found violations reports `3`, not `1`. The count cannot be
trusted, and reporting `0 violations` from a broken run is the failure
mode this whole layer exists to prevent.

Every summary line ends with its code and label, so a CI log is
self-documenting:

```
lintcrux: my_project: 3 violations (1 error, 2 warning), 2 new, 1 pre-existing [exit 2: new-violations]
```

A run with no findings ends `[exit 0: clean]`. From LintCrux 1.2, a run that
has findings but exits `0` never reads `clean` beside a count of errors. With
no gate (no `--exit-code`, no `--fail-on-new-violations` and no organization
ceiling) it ends `[exit 0: no gate requested]`. With a gate it passed, because
every finding is already in the baseline or the count is within the
organization's ceiling, it ends `[exit 0: gate passed]`:

```
lintcrux: my_project: 3 violations (1 error, 2 warning), 0 new, 3 pre-existing [exit 0: gate passed]
```

## Output format

One line per violation, in the shape every editor and log scraper
already knows how to click on:

```
rtl/top.sv:42:17: warning: [verilator/WIDTHTRUNC] Operator ASSIGNW expects 4 bits ...
```

Sorted by severity (fatal → none), then file, then line, then column, so a diff between two CI runs shows real changes rather than engine
scheduling order. Paths are shortened against the working directory.
With a baseline active, violations absent from it are annotated `(new)`.

Diagnostics go to stderr with two distinct prefixes: `lintcrux: note:`
(non-fatal: a skipped engine, a missing baseline) and
`lintcrux: error:` (fatal). Only the latter implies a non-zero exit.
`--import-edam` additionally prints non-fatal importer advisories as
`lintcrux: warning:`. A run that never reached the engines (a usage
error, an unloadable project) prints nothing on stdout, not even a
summary line.

## Missing engines

By default, an engine whose binary cannot be found **fails the run**
(exit `3`):

```
lintcrux: error: engine "verible" is unavailable: could not start
"verible-verilog-lint": No such file or directory. Install it, point at
it with --verible-path, drop it with --engine, or pass
--allow-missing-engines to tolerate its absence.
```

That strictness is the point. A job that asked for Verilator and
silently ran zero engines is a green build that means nothing. If you
genuinely want a partial run, say so with `--allow-missing-engines` and
the message is demoted to a note.

This covers every engine. `cdc` runs `yosys`, so a missing `yosys`
makes both the `yosys` and `cdc` engines unavailable, and the message
for either names `--yosys-path`. From 2.1 the `checkrtl` engine runs
`yosys` too, but it is off until a plugin is set, so a missing plugin
leaves it out of the run rather than failing it, unless `--engine
checkrtl` or the project names it.

The one thing the flag does not reach is an engine the organization's
policy mandates (`mandatoryEngines`, Enterprise, read by `lintcrux_pro`
only). A missing mandated engine fails the run with exit `3` whatever
`--allow-missing-engines` says, and the message begins
`mandated engine "<id>" is not available`. See
[Administration](../administration.md#mandatory-engines).

## Config overlay

`--config <path>` takes a **JSON** document using the same key names as
a `.lintcrux` project file, with every key optional. Present keys replace
the project's value wholesale; absent keys leave it alone.

```json
{
  "enabledEngineIds": ["verilator"],
  "defines": { "SYNTHESIS": "1" },
  "severityOverrides": { "verilator/UNUSEDSIGNAL": "note" }
}
```

Overlayable keys: `sourceFiles`, `includePaths`, `defines`, `topModule`,
`language`, `enabledEngineIds`, `severityOverrides`, `perEngineOptions`.
`name` and `rootPath` are not overlayable: they identify
the project.

An unknown key, a wrong-typed value, or an unparseable file **fails the
run** (exit `3`) rather than being ignored. A job whose severity
overrides silently did not apply reports the wrong answer.

Relative paths in the overlay resolve against the overlay file's own
directory.

## Baselines

`--fail-on-new-violations` compares the run against
`.lintcrux-baseline.json` in the project root (or `--baseline <path>`)
and fails only on violations the baseline does not contain. Matching is
by a fingerprint of `(rule, file, message)`: **not** line number, so adding an import above a violation does not turn it into a
regression. The file component is relative to the project root (a
source outside the root keeps its absolute path), so a baseline matches
from any checkout location.

The free CLI writes the baseline file:
[`lintcrux baseline set`](#lintcrux-baseline) freezes a run into it and
`lintcrux baseline clear` deletes it, with no license. LintCrux Pro writes
the same file from `lintcrux_pro baseline set` (which freezes the Pro run,
with managed waivers applied and the Pro CDC findings in it) and from
`Tools → Set Baseline from Current Run…` in the desktop app. With no
baseline present, every
violation counts as new and the run exits `2`, with a note saying where
the file was looked for. That is strict, not broken: you get a
fail-on-anything gate until you have a baseline to relax it with.

A baseline file that exists but cannot be parsed exits `3`. A gate that
cannot read its baseline must not wave the build through.

## SARIF output

`--export sarif --out lint.sarif` (or `--sarif lint.sarif`) writes SARIF
2.1.0 shaped for GitHub code scanning specifically:

- one `runs[]` entry per engine, with `tool.driver.name` set to the
  engine id;
- `artifactLocation.uri` **relative to the project root**, with
  `uriBaseId: "%SRCROOT%"` and a matching `originalUriBaseIds` entry.
  (Uploading absolute developer-machine paths produces an
  accepted-but-useless SARIF: the alerts land with no line annotations,
  because nothing in the checkout matches
  `/home/runner/work/repo/repo/rtl/top.sv` as a relative path.)
- `automationDetails.id` = `<project-name>/<engine-id>`, stable across
  runs so a re-upload supersedes the previous one instead of creating a
  new category;
- severity mapped to SARIF `level` (`fatal` and `error` → `error`,
  `warning` → `warning`, `note` → `note`, `none` → `none`), with
  `fatal` additionally recorded as `properties.lintcrux.severity`;
- `ruleId` without the engine prefix (`UNUSEDSIGNAL`, not
  `verilator/UNUSEDSIGNAL`);
- from 2.1, the source around each finding: `region.snippet` and a
  `contextRegion` of up to five lines either side, within the limits in
  [Source text in SARIF](../exports-and-ci.md#sarif-source-text).

A violation reported outside the project root (a system header, say) keeps its absolute path rather than becoming a `../..` escape, which
SARIF consumers reject.

The export contains **every** violation the run produced. A suppressed
violation keeps its result and gains a `suppressions` entry: `kind` is
`inSource` for an inline pragma and `external` for a managed waiver,
`status` is `accepted`, `justification` is the waiver's reason, and the
waiver id rides in `properties.lintcrux.waiverId`. Engine-specific
fields a result carries are written into its `properties` bag, never
onto the result itself, so the file validates against the SARIF 2.1.0
schema.

## Web builds

The web SARIF viewer ignores the command line entirely: it is driven by
the `?sarif=` query parameter instead. See
[The web viewer](../user-guide/web-mode.md).
