# Projects & engines

A LintCrux project tells the engines what to compile and how to run. This page covers the `.lintcrux` project file, importing an existing Vivado filelist or FuseSoC design, the engines and their binaries, auto-reload, and the session and workspace files that remember your UI state.

## The `.lintcrux` project file {#project-file}

A project is a single JSON file with a stable, version-controllable schema. It captures everything the engines need to reproduce a run:

- **`sourceFiles`**: the RTL files to lint, with an optional per-file language override in `sourceFileLanguages`.
- **`includePaths`**: include search paths.
- **`defines`**: preprocessor macros.
- **`topModule`**: the top module or entity.
- **`language`**: `verilog`, `systemverilog` (the default), `vhdl` or `mixed`.
- **`enabledEngineIds`**, which engines run (see [Which engines run](#which-engines)).
- **`severityOverrides`**: per-rule severity overrides (see [Severity & pragmas](severity-and-pragmas.md)).
- **`perEngineOptions`**: engine-specific options (see [Per-engine configuration](#per-engine)).

Relative paths resolve against the directory that holds the `.lintcrux` file, so a committed project works from any checkout location. Because the file is plain JSON, you check it into the same repository as your RTL and your whole team lints identically. The full schema is in the [project file reference](reference/project-file.md).

**Creating one.** **New Project…** on the welcome screen, or **New Tab** (++cmd+t++ / ++ctrl+t++), asks where to save, writes an empty `.lintcrux` whose `rootPath` is `"."` (the project file's own folder, so the project opens with the right root after it is copied or committed elsewhere), and opens it. `File → Open Source Files…` (++cmd+shift+o++ / ++ctrl+shift+o++) then adds the files you pick to the active project, stored relative to the project file with `/` as the separator on every system (from LintCrux 1.2; a project saved on Windows by an earlier version still opens on macOS and Linux), and re-runs the engines. A file the project already lists is not added twice, however its entry is spelled: from LintCrux 2.0 an older `rtl\top.sv` entry is rewritten as `rtl/top.sv` instead. The **Sources** tab in the left dock lists what the project holds and removes a file from it.

**Opening one.** `File → Open Project…` (++cmd+o++ / ++ctrl+o++), the welcome screen, or a `.lintcrux` path on the command line. Each project opens in its own tab; opening a project that is already open focuses its tab instead. Opening a project runs its engines immediately.

**On macOS, from Finder.** Double-clicking a LintCrux file, choosing LintCrux under `Open With`, or dropping a file on the Dock icon opens it the same way the matching command does, whether or not LintCrux is already running:

| File | Opens as |
|---|---|
| `.lintcrux` project, `<design>.crux-project` manifest | a new tab, as `File → Open Project…` does |
| `.lintcrux-workspace` | the whole workspace, as `File → Open Workspace…` does |
| `.lintcrux-session` | its project with the saved view, as `File → Open Session…` does |
| `.f` filelist | a new project written beside it, as `File → Import Vivado Filelist…` does |
| `.sarif` report | the read-only report viewer, as `File → Import SARIF report…` does |
| `.v` `.vh` `.sv` `.svh` `.vhd` `.vhdl` source | added to the active project, as `File → Open Source Files…` does (with no project open, LintCrux says so) |

A file of any other type is refused with a message naming it. (macOS types `.f` as Fortran source, together with `.for`, so it also offers LintCrux for a `.for` file; that one is refused.)

On Linux the AppImage's desktop entry claims the same file types, so a file manager offers LintCrux for them, with one exception: `.f`, which every Linux desktop reads as Fortran source. Open a filelist from inside LintCrux (`File → Import Vivado Filelist…` or `lintcrux --import-filelist`); a double-clicked `.f` goes to your Fortran editor.

**From the command line, and on Linux and Windows.** The same files named on the command line, `lintcrux top.sv ci.sarif` or a file manager's double-click that starts LintCrux, open the same way, in the order named (from LintCrux 2.1; earlier versions opened only the projects). A relative path is read from the folder you ran the command in. A `.f` named that way is not converted, because converting writes a project file beside it: LintCrux says so and names `--import-filelist`, which does.

**On Windows and Linux, into the window already open.** From LintCrux 2.1, when LintCrux is running, a file you open with it from the file manager, or name on the command line (`lintcrux top.lintcrux`, `lintcrux rtl/top.sv`), opens in the running window, which comes to the front, exactly as the table above describes; no second window appears. A command line that carries any option (`lintcrux --no-restore top.lintcrux`), names no file, or names a `.f` filelist opens a window of its own, as before. The Open Core and Pro builds each keep their own window.

## Opening a design with `<design>.crux-project` {#crux-project}

A design usually spans more than one EDACrux product: the dump in WaveCrux, the RTL in NetCrux, the lint project in LintCrux, the regression suite in SimCrux. A design manifest (a file named after the design, like `uart_tx.crux-project`, at the root of your design) names all of them. It is a small YAML file you write once and check in alongside the RTL:

```yaml
# uart_tx.crux-project
version: 1
name: uart_tx

design:
  top: uart_tx
  sources:
    - rtl/uart_tx.v

artifacts:
  waveform:   sim/uart_tx.vcd
  lint:       project.lintcrux
  simulation: simcrux.yaml
```

LintCrux's part is the `lint` artifact: the `project.lintcrux` the manifest points at. Every path is relative to the manifest's own directory, so the file travels with the repository.

**Opening a manifest.** Choose it in `File → Open Project…` (the dialog lists `.crux-project` files alongside `.lintcrux` projects), or pass its path on the command line (`lintcrux uart_tx/uart_tx.crux-project`): LintCrux opens the project the manifest's `lint:` entry names. A manifest with no `lint:` entry, or one naming a file that is missing, is reported rather than opened. A design folder holds exactly one manifest; if it holds two, LintCrux names both and opens neither, so remove or merge the extra.

A manifest still named with the old bare name `.crux-project` opens too, and LintCrux asks you to rename it to `<design>.crux-project`: a later release stops reading the old name.

**Everything except `version` is optional.** A design that has a dump but no lint project yet just omits the `lint:` line. Keys a newer release understands and an older one does not are ignored, so a manifest never becomes unreadable.

A design manifest holds no view state and no personal settings: it says what the design *is*, not how you last looked at it. That is what sessions are for.

## Importing a Vivado filelist {#filelist}

If you already maintain a `.f` filelist, you do not have to retype it. Choose `File → Import Vivado Filelist…` and select the `.f`: LintCrux resolves nested `-f` includes, `+incdir+`, `+define+` and environment variables, writes `<name>.lintcrux` beside the filelist, and opens it. The same conversion is available from the command line with `lintcrux --import-filelist rtl.f`, which prints the path of the project it wrote and then lints it. A filelist that cannot be read or converted exits `65`.

## Importing a FuseSoC project (EDAM) {#edam}

If your design is packaged as FuseSoC `.core` files, let FuseSoC do the resolution and hand LintCrux the **EDAM** file it generates. Run `fusesoc run --target=lint --setup <core>`, then either choose `File → Import FuseSoC EDAM…` and pick the `.eda.yml` from the FuseSoC build directory, or run `lintcrux --import-edam <design>.eda.yml`. The import carries the resolved source list with per-file languages, include directories, defines, the top module, Verilator options, and any `.vlt` waiver files (routed to Verilator only). Which FuseSoC core contributed each file is recorded in the generated project as `sourceFileProvenance`. Anything the importer skips is reported as a warning rather than silently dropped. The [Lint a FuseSoC core](cookbook-fusesoc.md) recipe walks through it.

You can also point the headless binary directly at loose files with `lintcrux foo.v bar.sv --top top_module`. It builds an ad-hoc project rooted at the files' common directory, inferring the language from their extensions. A positional argument that is neither a `.lintcrux` nor a lintable source file is reported as an error rather than skipped: a typo must not produce a clean run over zero files.

!!! tip "Language is detected per file"
    Each engine receives only the sources in a language it supports: GHDL sees only the VHDL files, the other engines only the Verilog and SystemVerilog files. A mixed-language project runs the Verilog engines over the Verilog sources and GHDL over the VHDL sources in the same run, and an engine left with no compatible file is skipped.

## Per-engine configuration {#per-engine}

LintCrux registers twelve engines. Six run a real tool as a subprocess and normalize its output; `checkrtl` runs a Yosys plugin; the other five, `cdc`, `constraints`, `netlist`, `liberty` and `gatelevel`, are LintCrux's own analyses. The table lists the engines configured here; the others are described [below](#binaries) and on their own pages.

| Engine id | Tool and invocation | Languages | Options in `perEngineOptions` |
|---|---|---|---|
| `verilator` | Verilator, `--lint-only` with `-Wall` by default | Verilog, SystemVerilog | `warnFlags` (the `-W*` selectors), `extraOptions` (raw flags), `waiverFiles` (`.vlt` files) |
| `verible` | `verible-verilog-lint` | Verilog, SystemVerilog | `ruleProfile`, `rulesConfigSearch`, `textModeFallback`, `extraOptions` |
| `slang` | Slang | Verilog, SystemVerilog | `textModeFallback`, `extraOptions` |
| `yosys` | Yosys `hierarchy -check` + `check -assert` | Verilog, SystemVerilog (see [below](#yosys-systemverilog)) | `workingDirectory` |
| `ghdl` | GHDL `-a` (`-s` with `syntaxOnly`) | VHDL | `warnFlags` (the `--warn-*` classes), `std` (the VHDL standard), `syntaxOnly`, `extraOptions` |
| `svlint` | Svlint | Verilog, SystemVerilog | `configPath`, `extraOptions` |
| `cdc` | Structural clock-domain-crossing lint | Verilog, SystemVerilog |: (no binary of its own; it drives Yosys: see [Clock-domain crossings](cdc.md)) |
| `checkrtl` (from 2.1) | The checkrtl Yosys plugin, `checkrtl -rule clocks -all` (see [below](#checkrtl)) | Verilog, SystemVerilog | `rules`, `blackboxedModules`, `workingDirectory` |

From LintCrux 1.2, when the Verilator in use is 5.038 or later, LintCrux reads Verilator's own SARIF output (`--diagnostics-sarif-output`, written to a temporary file) instead of parsing its text. The findings are the same: same rules, severities, messages and locations. An older Verilator, or a SARIF file that is missing or unreadable, falls back to the text. If a Verilator release attaches suggested edits (SARIF `fixes`) to a result, they are kept on the finding and written back out by SARIF export; LintCrux does not apply them.

Defines, include paths and the top module are project-level, so every engine that understands them receives them. The option keys and their defaults are in the [project file reference](reference/project-file.md). Engines run in the project root, whatever folders the sources are in (see [Where the engines run](reference/project-file.md#engine-working-directory)), and `extraOptions` passes raw flags to any of them (see [Raw flags for any engine](reference/project-file.md#extra-options)). Engine options are edited in the `.lintcrux` file; `Settings → Engines` configures binaries and severity overrides, not engine flags.

### Which SystemVerilog the Yosys engine reads {#yosys-systemverilog}

From LintCrux 1.2, the `yosys` engine reads SystemVerilog sources with yosys-slang (`read_slang`) when the Yosys in use includes it, as the OSS CAD Suite build does, and with Yosys's built-in reader (`read_verilog -sv`) otherwise. Verilog sources always use the built-in reader. The built-in reader accepts a subset of SystemVerilog: it stops on some constructs ordinary designs use, such as `return` inside a function or package-scoped names.

When Yosys cannot read the sources, LintCrux reports one `yosys/frontend-failed` finding instead of the parser error. That covers a source or include file Yosys could not open, a syntax error the built-in reader gave up on, and a construct the reader (or yosys-slang) does not support. The finding names where Yosys stopped, says that the check pass (logic loops, multiple drivers, latches) did not run, and, when the built-in reader stopped on SystemVerilog, says how to select a Yosys with yosys-slang. The design was not checked, so the headless binary exits `3`.

When Yosys stops on an error in the design instead, the error is reported as a finding, with a `yosys/check-not-run` note saying the check pass did not run. Most of these come from `hierarchy -check`: a module that is not part of the design (`yosys/unknown-module`), a port or parameter the instantiated module does not have (`yosys/unknown-port`, `yosys/unknown-parameter`), a top module that does not exist (`yosys/module-not-found`), or a [`--param`](cli/invocation.md) value Yosys cannot decode (`yosys/bad-parameter-value`). A module defined twice (`yosys/module-redefinition`) and the design errors yosys-slang reports, such as an unknown module, are reported the same way. These are ordinary findings: the run is gated by `--exit-code` and `--fail-on-new-violations` as usual, and its export is written.

### Where Yosys findings are located {#yosys-locations}

From LintCrux 2.1, a logic loop (`yosys/logic-loop`) is reported at the source line of the first cell on the loop, with the loop's other cells and wires as related locations, and a latch (`yosys/latch-inferred`) at the `always` block that infers it. LintCrux 2.0 reported both at line 1 of a placeholder file, `<yosys>` or `<module:NAME>`; only a finding Yosys names no source for still goes there.

The Yosys check also asks Yosys to warn about every latch it infers. A Yosys that logs latches as plain text (0.52, the Ubuntu package) showed none of them to LintCrux 2.0, so a design with a latch looked clean; it now reports them like any other Yosys. On such a Yosys a latch is a new finding against a baseline set with 2.0.

The line `ERROR: Found N problems in 'check -assert'.` that ends a run with findings is reported as `yosys/check-summary`, a note, whatever Yosys labels it, because it counts findings reported on their own lines. LintCrux 2.0 reported it as `yosys/found-problems-in-check` at error severity, so a design with one logic loop had two errors.

What you recorded against the 2.0 locations still applies:

- **Baselines**: a baseline set with 2.0 still holds a moved loop, latch or check summary, so `--fail-on-new-violations` does not report them as new. The next baseline you set stores the new locations.
- **Bookmarks**: a bookmark made in 2.0 on one of these findings shows on it at its new line, and after a run it moves to that line.
- **Managed waivers** <span class="tier tier-pro">Pro</span>: a waiver recorded at `<yosys>` or `<module:NAME>` still matches the finding at its new line, and Waiver Review offers to move it there; a waiver written against `yosys/found-problems-in-check` matches `yosys/check-summary` through the rule-alias table. See [Matching scope](waivers.md#matching).

### Which engines run {#which-engines}

`enabledEngineIds` selects the engines. From LintCrux 2.1, three engines are added to the list when the project asks for them another way: `netlist` when a rule under `perEngineOptions.netlist.rules` is on (see [Netlist rules](netlist-rules.md#turning-on)), and `liberty` and `gatelevel` when the project names Liberty files (see [Liberty libraries](liberty.md#naming) and [Gate-level netlists](gate-level.md#running)). `netlist` and `gatelevel` need Yosys; `liberty` starts no program. **An empty list means every registered engine**, which is what a new or imported project starts with, so list only the engines you have installed if you do not want the rest reported as unavailable, keeping in mind that a project with a netlist rule on or with Liberty files still needs Yosys for the engines it adds. On the command line, `--engine <id>` (repeatable) replaces the whole selection for one headless run without editing the file, so it leaves those three engines out unless it names them. `--allow-missing-engines` lets a headless run go ahead without an engine that is not installed.

### Verible rule profiles

Verible can be pointed at a named, curated rule selection instead of its own defaults:

```json
"perEngineOptions": {
  "verible": {"ruleProfile": "lowrisc"}
}
```

`lowrisc` is the lowRISC / OpenTitan Verilog style guide, the one Ibex and OpenTitan follow, packaged so you do not have to transcribe it. See [Rule profiles](reference/project-file.md#rule-profiles).

A `.rules.verible_lint` in the project root turns on Verible's config search by itself, and a `.svlint.toml` in the project root is passed to Svlint with `--config`: even for sources that live outside the root. LintCrux names every source on Svlint's command line, so it honors the file's `exclude_paths` itself: a source whose path relative to the project root matches one of those regular expressions (for example `exclude_paths = ["external_lib/"]` under `[option]`) is left out of the Svlint run, and the other engines still lint it. A list that excludes every source makes the Svlint run fail rather than report a clean result. With no `.svlint.toml` Svlint would switch on every rule it has, including rules that contradict each other (`keyword_forbidden_logic` against `keyword_forbidden_always_ff`, `prefix_module` against `uppercamelcase_module`, naming patterns that reject almost every name), so a clean design came back with hundreds of warnings that no code could satisfy. When nothing supplies a configuration, LintCrux instead runs Svlint with its own `simsynth` rule set, the functional one: blocking assignments in `always_ff` and `always_latch`, non-blocking assignments in `always_comb`, a `case` without `default`, an `always` with no edge, `unique` and `priority`, `===` and `!==`, procedural continuous assignments, an `enum` without a type, and a `function` without `automatic`. It holds no naming, layout or header rule. A configuration of your own replaces it entirely: a `.svlint.toml` in the project root, one in a directory above it (Svlint searches upward), the `configPath` option, a `--config` among the engine's extra arguments, or the `SVLINT_CONFIG` environment variable. To lint against more rules, start your `.svlint.toml` from one of the rule sets that ship with Svlint (`designintent`, `style`, `verifintent`) or from `svlint --config-example`. Set `"rulesConfigSearch": true` under `perEngineOptions.verible` to have Verible look for per-directory `.rules.verible_lint` files when the root has none. With the Pro lint cache on, editing either file invalidates that engine's cached result.

### Svlint parse limitations {#svlint-parse-limitation}

Svlint's parser follows the IEEE 1800 grammar to the letter and has gaps of its own, so it rejects some files that the other engines accept: `inside` in a generate-if condition, for one, or a module header with two or more parameters after `` `resetall ``. LintCrux runs the Svlint you give it and does not patch it.

From LintCrux 2.1, when Svlint reports a parse error on a file that another engine in the same run parsed, LintCrux reports it as a note about Svlint, not as an error in the design. The finding has the rule `svlint/parse-limitation`, severity note, at the position Svlint reported, and its message names the engines that parsed the file:

```text
svlint could not parse this file, so svlint did not lint it; slang and verilator parsed it without a syntax error
```

An engine counts as having parsed the file when it is Verilator, Slang or Verible, it finished (it did not fail, time out or get canceled), the file was among its sources, and it reported no syntax error for the file. Verilator and Slang read the whole design and stop reporting after a number of errors, so either one that reports a syntax error anywhere in the run is not counted for any file of that run; Verible reads each file on its own. A file that no engine could parse keeps Svlint's `svlint/parse_error` at error severity, and so does any parse error when Svlint is the only engine that ran.

The note is still a finding. `--exit-code` and the organization threshold count it like any other finding, and a severity override or waiver on `svlint/parse-limitation` applies to it. In the `--json` document, `raw.parsed_by` lists the engines that parsed the file and `raw["svlint.original"]` keeps Svlint's own rule, message, line and column. Svlint's entry in `engine_runs` stays `completed`.

!!! warning "Baselines and waivers set before 2.1"
    A baseline entry or a managed waiver recorded against `svlint/parse_error` on a file that another engine parses no longer matches, because the finding now has another rule. With `--fail-on-new-violations` the note counts as new until you set the baseline again; a waiver has to name `svlint/parse-limitation`.

To keep such a file out of Svlint's run altogether, list it in `exclude_paths` (see above).

### Engine binaries {#binaries}

**LintCrux does not ship the engines**: install them and put them on `PATH` (see [Installation & first run](getting-started.md#engines)). Each engine's binary is resolved in this order:

1. A per-launch command-line flag: `--verilator-path`, `--verible-path`, `--slang-path`, `--yosys-path`, `--ghdl-path`, `--svlint-path`.
2. `Settings → Engines → Engine binary paths` → **Custom** → **Binary path**. The **Probe** button runs the engine's version command and shows the detected version, so you can confirm the path before you rely on it. The choice is saved and restored at the next launch, before any restored tab runs its engines.
3. Otherwise the bare executable name, resolved against `PATH`.

**Auto-detect** is the `PATH` lookup. Auto-detect and Custom are the only choices offered, because no engine binaries ship with LintCrux. A setting saved as Bundled by an earlier version still loads, shows as Auto-detect, and finds the binary through `PATH` unless the `LINTCRUX_BUNDLED_BIN_DIR` environment variable names a root directory containing a per-platform subdirectory (`macos-universal`, `linux-x86_64` or `windows-x86_64`) that holds each binary named by its engine id.

The `cdc` engine has no binary of its own and no row in `Settings → Engines`: it runs the `yosys` that the **Yosys check** row (or `--yosys-path`) selects.

From LintCrux 1.2 there is an eighth engine, `constraints`, which checks FPGA pin-constraint files (`.pcf`, `.lpf`, `.cst`, and from 2.1 `.ccf`) against the top module's ports, and from 2.1 the objects SDC and XDC files name against the design. It is also LintCrux's own, takes its ports from a Yosys elaboration, has no row in `Settings → Engines`, and has nothing to check unless the project lists constraint files. See [Pin constraints](pin-constraints.md).

From LintCrux 2.1 there is a ninth engine, `checkrtl`: see [checkrtl](#checkrtl) below. It is a Yosys plugin rather than a program, so its row in `Settings → Engines` names a plugin file, and it is off until you set one.

From LintCrux 2.1 there is a tenth, `netlist`: LintCrux's own rules over the netlist Yosys elaborates: `netlist/initial-value`, `netlist/unreset-control`, `netlist/strobe-from-logic`, `netlist/enable-from-logic`, `netlist/iob-flop` and `netlist/sync-in-srl`, the last of which also synthesizes the design for the project's target family and is allowed more time for it (see [Netlist rules](netlist-rules.md#sync-in-srl)). Every netlist rule is off until the project turns it on with one line, `"perEngineOptions": {"netlist": {"rules": ["initial-value"]}}`, or with its switch under `Settings → Engines → Rules off by default`. With no rule on, the engine does not run at all; with one on, it runs whether or not `enabledEngineIds` names it. It uses the same `yosys` as CDC. See [Netlist rules](netlist-rules.md).

From LintCrux 2.1 there are two more, and both run only when the run names Liberty files. The eleventh, `liberty`, checks the Liberty libraries themselves, each file and the corners of each library against each other, and starts no program (see [Liberty libraries](liberty.md)). The twelfth, `gatelevel`, checks a gate-level netlist against the run's Liberty cells, reading it with the same `yosys` as CDC (see [Gate-level netlists](gate-level.md)).

The desktop app lists each engine's run status (Pending, Running, Completed, Failed, Binary not available, Canceled) in the **Details** pane while no violation is selected; one engine being unavailable does not stop the others. The headless binary is stricter: a missing engine fails the run unless you pass `--allow-missing-engines`: see [Missing engines](cli/invocation.md#missing-engines).

### The Yosys time limit {#yosys-time-limit}

LintCrux stops an engine that goes quiet for too long, so an engine that has hung does not hold a tab forever. The desktop app allows each engine two minutes without output, and the headless binary five minutes. The Yosys check, CDC, Constraints and, from 2.1, Netlist, checkrtl and Gate-level engines elaborate the whole design with Yosys before they report anything, which on a large design can take longer than that while Yosys is still working.

From LintCrux 1.2 these engines are allowed time in proportion to the size of the source files they elaborate: about four minutes for every 64 MB of source, never less than the two or five minutes every engine gets, and up to twelve hours. A five-million-gate structural netlist is 660 MB of Verilog; Yosys read and elaborated it in under seven minutes on a fast desktop, and LintCrux allows it 44 minutes, so a machine several times slower still finishes. Verilator, Verible, Slang, Svlint, GHDL and Liberty keep their fixed limit.

`Settings → Engines → Yosys time limit` changes it for the next run: **Automatic** (the default), **Extended** (four times the automatic time) or **No limit** (these engines run until they finish or you choose **Cancel Run**). In the headless binary, `--engine-timeout` names one limit for every engine and replaces the automatic one; see [Invocation](cli/invocation.md).

!!! note "Every engine ships rule metadata"
    Every engine has entries in the bundled rule database. The seven engines of LintCrux 1.1 had 646 rules with default severity, tags and documentation links, browsable from the **Rules** tab in the left dock. Where that metadata came from differs per engine: the Verilator, Verible, Slang and GHDL ids are checked against real releases; Svlint's 159 rules are enumerated from the binary itself; CDC's are LintCrux's own; and Yosys' come from LintCrux's message-pattern table, because Yosys does not name its checks. See the [rule database reference](reference/rule-database.md). From 1.2 an eighth engine, `constraints`, adds ten first-party rules and the other engines gain a few, 664 in all (see below). From 2.1 `netlist` adds thirteen first-party rules (see [Netlist rules](netlist-rules.md)), `checkrtl`, `liberty` and `gatelevel` bring their own, and Svlint's list also holds `parse-limitation`, the note described under [Svlint parse limitations](#svlint-parse-limitation).

### checkrtl {#checkrtl}

From LintCrux 2.1, the `checkrtl` engine runs checkrtl, the structural RTL checker of [chipsalliance/uhdm2rtlil](https://github.com/chipsalliance/uhdm2rtlil) (Apache-2.0), on your design: clock-domain crossings, reset-domain crossings, asynchronous resets without a reset synchronizer, resets computed from register outputs, signals synchronized separately and combined again, and clock gating. It reads the design before synthesis, as the CDC engine does, and its findings sit beside the CDC engine's: a crossing both engines report into a register of the top module is shown once, naming both. A reviewed crossing is the exception: the CDC engine's note and checkrtl's finding for the same register stay two rows. In open core checkrtl does not know about a review in `cdc.yaml`, so its finding stays an error; in LintCrux Pro the `cdc.yaml` reaches checkrtl as its waivers (see [CDC](cdc.md#checkrtl)), and both rows are notes.

checkrtl is a Yosys plugin. LintCrux does not ship it, and a plugin runs only in the Yosys it was built for:

1. Install a Yosys of version 0.71 or later, such as an [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build) build, and select it in the **Yosys check** row of `Settings → Engines` (or pass `--yosys-path`).
2. Build the plugin with that Yosys's `yosys-config`, following the plugin's README. The LintCrux source tree has a script that does it: `tool/build_checkrtl_plugin.sh <uhdm2rtlil checkout> <yosys bin directory> checkrtl.so`.
3. In `Settings → Engines → checkrtl`, choose **Custom** and enter the file in **Plugin file**, or pass `--checkrtl-plugin checkrtl.so` to the headless binary. **Probe** runs the plugin on a small two-flop design in the selected Yosys and shows that Yosys's version, or the plugin's own message when it cannot run there.

With no plugin set, the engine is off: it is not run and not reported. A project that names `checkrtl` in `enabledEngineIds`, or `--engine checkrtl`, without a plugin reports it unavailable. A plugin built for another Yosys stops with both Yosys version lines, and LintCrux shows that message as the engine's failure; rebuild the plugin for the Yosys you use. A run that crashes, or ends without checkrtl's complete report, fails the engine: it is never a clean result. When checkrtl refuses an argument, such as a rule in `rules` that an older plugin does not know, the run reports `checkrtl/bad-option` with checkrtl's own message, and nothing about your design. On Windows, where the temporary directory is under your user profile, a profile name with a space works when the project is under the same profile; otherwise LintCrux says so and does not start the engine, and pointing `TMP` at a directory without spaces fixes it.

The engine runs the clock and reset rules (`-rule clocks`) and reports what checkrtl leaves out by default too. One of those is a crossing into a register whose enable is synchronized from the source clock (`qualified`): it is very likely protected, so LintCrux reports it as a warning for you to confirm that the data is held while the enable crosses. Every other finding has the severity checkrtl gives its rule. Rule ids are `checkrtl/<rule>`, for example `checkrtl/cdc` or `checkrtl/rstglitch`, with checkrtl's kind of finding in the details. A finding sits on the block that writes the register; the launching register and the declaration are its related locations. To run more of checkrtl's rules, list them in the project file:

```json
"perEngineOptions": {
  "checkrtl": {"rules": ["structure", "xctrl"]}
}
```

When the project lists SDC files among its [constraint files](pin-constraints.md#inputs), LintCrux passes each one to checkrtl with `-sdc`, and checkrtl's `sdc` rule checks the design against them: a clock of the design no SDC declares, and a clock on an object the design does not have. XDC files are not passed (see [Clock coverage](pin-constraints.md#clocks)). A clock that checkrtl and the `constraints` engine both find undeclared is shown once, naming both.

`structure` (signals and logic) and `dft` (scan and testability) are checkrtl's rule groups; any single rule id, such as `xctrl` (registers without reset that decide what reset registers capture), works too. The rules and their severities are in the [rule database](reference/rule-database.md), with links to checkrtl's own rule table.

From LintCrux 2.1 the project's [held test pins](cdc.md#held-test-pins) (`testModePins`, `--test-mode`, or an SDC `set_case_analysis` on a port) are passed to checkrtl as `-testmode <port>=<value>`. checkrtl's `rstglitch` rule reports an asynchronous reset computed from two registers (`computed`) and, since the engine passes `-all`, one computed from a register and a port (`gated`), the shape of a reset synchronizer with a test bypass. A held pin is a constant to it, as it is to the CDC engine's [`cdc/async-reset-from-logic`](cdc.md#async-reset), so the bypass stops being reported by both. A reset both engines report on the same flop is one row, naming both.

A finding checkrtl marks waived is kept, as a note. checkrtl waives a finding when the signal carries `(* checkrtl_waive *)`, when the capturing register of a one-flop crossing carries `(* ASYNC_REG = "TRUE" *)`, or when a waiver file accepts it. A waived crossing (`cdc` or `cdcbus`) is reported as `checkrtl/reviewed-crossing`, the same kind of note as the CDC engine's `cdc/reviewed-crossing`, with the waiver's reason in its message; any other waived finding stays under its own rule id, as a note that names the waiver. Neither is dropped from the table, and the summary note counts the waived findings apart.

### Version drift

Engines rename and retire rules between releases. LintCrux carries a rule-alias table mapping retired rule ids to their current names (for example `verilator/UNUSED` → `verilator/UNUSEDSIGNAL`); the Pro managed-waiver matcher consults it so a waiver written against an old id still matches. Inline source pragmas and severity overrides match the id exactly. Pin the engine versions your CI image installs and use the same versions locally.

## Auto-reload {#auto-reload}

`Settings → General` has an **Auto-reload on source change** setting that decides what happens when you save a source file of an open project:

- **Prompt me first** (the default): a notice says the source files changed and offers **Re-run now**, which runs the tab's engines. From 1.1 it is a banner across the top with **Ignore** and **Re-run now**, which stays until you choose; **Ignore** dismisses it without running anything.
- **Re-run automatically**: the engines re-run shortly after the save, re-linting only the changed files where an engine supports it.
- **Do nothing**: no files are watched; re-run with ++f5++ or the toolbar run button.

From LintCrux 1.2 the three options are labeled **Prompt**, **Auto** and **Off** so they fit the settings row; they do what **Prompt me first**, **Re-run automatically** and **Do nothing** do above.

Each tab watches its own project's source files, so a save re-runs only that project. The choice applies to the current session; it is not saved across restarts.

## Sessions & workspaces {#sessions}

LintCrux remembers your UI state separately from the project. A project file describes the RTL inputs; a session or workspace describes the lens on top.

A **`.lintcrux-session`** file is a snapshot of one tab: the project it belongs to, the active severity and engine chips, the rule/message and file-glob filter text, the sort column and direction, the selected rule, the active filter-preset name, and the view mode. `File → Save Session As…` (or the toolbar button) writes one for the active tab; restore it with `File → Open Session…`, **Open Session…** on the welcome screen, or `lintcrux --session debug.lintcrux-session`. Opening a session opens the project it names, or focuses its tab if it is already open, and then applies the filters and sort on top. The project path is stored absolute, so a session file is tied to the machine and checkout it was saved from. See the [session file format](reference/session-file.md).

### Workspaces {#workspaces}

A **`.lintcrux-workspace`** file captures the whole window instead: every open tab and pane. Use `File → Save Workspace As…` and `File → Open Workspace…`, or launch with `--workspace <file>`. The current workspace is also saved automatically and restored on the next launch while `Settings → General → Restore tabs on launch` is on; a change to that setting takes effect on the next launch, and turning it off keeps the saved workspace on disk. If a saved workspace stops the app from starting, launch with `--no-restore` (skip the restore this once) or `--reset` (clear the saved workspace and per-tab session state; settings are kept).

Open several projects in tabs with ++cmd+t++ / ++ctrl+t++, cycle them with ++ctrl+tab++ and ++ctrl+shift+tab++, and close a tab with ++cmd+w++ / ++ctrl+w++.

1. **Split the view to compare two projects.**

    With both projects open as tabs, press ++cmd+backslash++ / ++ctrl+backslash++, or click **Split Pane Right** at the right end of the tab bar (from LintCrux 2.1): the active tab moves into a new pane to the right. Drag the divider between the panes to resize them (from 2.1); double-click it for an even split again.

2. **Move between and close panes.**

    Run **Focus Other Pane**, **Move Tab to Other Pane** and **Close Pane** from the `View` menu or the command palette (++cmd+shift+p++ / ++ctrl+shift+p++). These actions have no default keyboard shortcut.

Session and workspace files are desktop-only; the headless `lintcrux` binary accepts `--session` and `--workspace` and ignores them.

!!! note "Next steps"
    With a project configured and a run on screen, move on to [The violations dashboard](violations.md). For switching among many projects at once, see [multi-project workspaces](integrations.md#workspace) <span class="tier tier-pro">Pro</span>.
