# Liberty libraries

From LintCrux 2.1, the `liberty` engine checks Liberty (`.lib`) libraries: each file on its own, and the corners of one library against each other. It reads `.lib`, `.lib.gz`, `.liberty` and `.liberty.gz` files, starts no program and needs no design, so a team that builds or assembles cell libraries can run it in CI over the libraries alone. Its findings are ordinary violations: they land in the same table as every other engine's, sit on the line of the cell, pin or attribute they are about, and filter, waive, baseline and export to SARIF the same way. The engine is Open core.

`lintcrux liberty-diff` lists what changed between two releases of a library. See [below](#liberty-diff). Given a gate-level netlist as well, the `gatelevel` engine checks its instances against the same files: see [Gate-level netlists](gate-level.md).

## Naming the libraries {#naming}

The corners of a library are declared, never guessed from file or library names: two libraries are compared only when you say they are one.

- **On the command line**, `--liberty <file>` names a corner of the library group `default`, in order. `--liberty-group <name>=<file>` names a corner of the group `name`. With no project or source file, the run checks the Liberty files alone:

    ```
    lintcrux --liberty hd_tt.lib --liberty hd_ss.lib --liberty hd_ff.lib
    lintcrux --liberty-group std=hd_tt.lib --liberty-group std=hd_ss.lib \
             --liberty-group sram=sram_tt.lib
    ```

- **In the project file**, `libertyFiles` is the group `default` and `libertyGroups` holds the others. See [Project file format](reference/project-file.md#liberty-files). The command-line flags add to them for one run.

The **reference corner** is the first file of a group. Every other corner is compared with it, and a finding in another corner gives the reference corner's line as a related location. There is no majority vote: the answer never depends on how many corners agree.

The engine runs whenever the run names Liberty files, whatever the project's `enabledEngineIds` says. `--engine` replaces the selection for one run, so `--engine verilator` leaves it out. Named by `--engine liberty`, by `enabledEngineIds` or by an organization policy in a run that names no Liberty file, the engine does not run and the run says so: nothing was checked, so it never shows as a clean run. In the app, the Sources panel lists a project's Liberty files under **Liberty files**, each once, with the same remove button as a source; removing one takes it out of every group that names it. The file on disk is not touched.

## The rules {#rules}

| Rule | Severity | Reported at |
|---|---|---|
| [`liberty/parse-failed`](#parse-failed) | Error | The line the reader stopped at |
| [`liberty/single-corner`](#single-corner) | Note | The `library` line of the group's one file |
| [`liberty/group-mismatch`](#group-mismatch) | Error | The `library` line of the corner that shares no cell |
| [`liberty/cell-missing-from-corner`](#cell-missing-from-corner) | Warning | The `library` line of the corner that lacks the cell |
| [`liberty/pin-mismatch-across-corners`](#pin-mismatch-across-corners) | Error | The pin, or its `function`, in the other corner |
| [`liberty/cell-attribute-mismatch-across-corners`](#cell-attribute-mismatch-across-corners) | Warning | The `dont_use` line |
| [`liberty/pg-pin-mismatch-across-corners`](#pg-pin-mismatch-across-corners) | Error | The `pg_pin`, its `pg_type`, or the cell when the `pg_pin` is missing |
| [`liberty/missing-related-power-pin`](#missing-related-power-pin) | Warning | The pin |
| [`liberty/missing-related-ground-pin`](#missing-related-ground-pin) | Warning | The pin |
| [`liberty/unknown-related-pin`](#unknown-related-pin) | Error | The `related_power_pin` or `related_ground_pin` line |
| [`liberty/function-unparseable`](#function-unparseable) | Error | The expression's line |
| [`liberty/function-unknown-name`](#function-unknown-name) | Error | The expression's line |
| [`liberty/duplicate-cell`](#duplicate-cell) | Warning | The second declaration |

### liberty/parse-failed {#parse-failed}

The file cannot be read as Liberty: a syntax error, a group never closed, a gzip error, or no `library` group. The finding carries the analysis-failed marker, so the headless binary exits `3` on it, and the file's group is not compared: a comparison against part of a group could report cells missing that are not.

### liberty/single-corner {#single-corner}

A group has one file, so no corners were compared. The checks of the file on its own still ran. Give every corner of the library to the same group to compare them.

### liberty/group-mismatch {#group-mismatch}

Two files of one group share no cell, so they are not corners of one library: a standard-cell library and a memory macro given as plain `--liberty`, for example. Nothing else is compared for that pair. Put them in separate groups with `--liberty-group` or `libertyGroups`.

### liberty/cell-missing-from-corner {#cell-missing-from-corner}

A cell of the reference corner is missing from another corner, or a cell of another corner is missing from the reference. Typical when a hardened macro's timing view was regenerated in one corner and not another.

### liberty/pin-mismatch-across-corners {#pin-mismatch-across-corners}

For a cell in both corners: a pin or bus in one corner only, or a different direction, bus range, `clock`, `function` or `three_state`. Functions are compared by truth table, so `!(A&B)` and `!A+!B` are the same function. Over more than 16 inputs they are compared as text, and the finding says so. A function with a finding of its own (below) is left out of the comparison. The pins declared inside a bus or bundle (`pin (Q[0])` inside `bus (Q)`) are compared too, when both corners declare them: a member without a direction or `clock` has its bus's, and a member's `function` is compared when both corners give one.

### liberty/cell-attribute-mismatch-across-corners {#cell-attribute-mismatch-across-corners}

A cell is `dont_use` in some corners and not in others, so synthesis would use it in one corner and avoid it in another.

### liberty/pg-pin-mismatch-across-corners {#pg-pin-mismatch-across-corners}

A `pg_pin` is in one corner only, or its `pg_type` differs (`primary_ground` in one corner, `primary_power` in another).

### liberty/missing-related-power-pin {#missing-related-power-pin}

In a cell that declares `pg_pin`s, a signal pin has no `related_power_pin`, so a tool cannot tell which rail the pin is referenced to. An output whose function is the constant `0` (a tie-low cell) needs no power pin. A cell without any `pg_pin`, as some open libraries are written, is not checked.

### liberty/missing-related-ground-pin {#missing-related-ground-pin}

The same for `related_ground_pin`. An output whose function is the constant `1` (a tie-high cell) needs no ground pin.

### liberty/unknown-related-pin {#unknown-related-pin}

A `related_power_pin` or `related_ground_pin` names a pin the cell does not declare as a `pg_pin`, for example `VSS` in a cell whose rails are `VPWR` and `VGND`.

### liberty/function-unparseable {#function-unparseable}

A `function`, `three_state`, or `ff` or `latch` expression (`next_state`, `clocked_on`, `enable`, `data_in`, `clear`, `preset`) is not a Liberty Boolean expression, such as `"D &"`.

### liberty/function-unknown-name {#function-unknown-name}

An expression names something that is neither a pin of the cell, a bit of one of its buses (`A[3]`), nor a state variable of its `ff` or `latch` group, its `ff_bank` or `latch_bank` (`IQ` and `IQ[0]` for `ff_bank (IQ, IQN, 4)`) or its `statetable`. In a cell with two or more `ff` or `latch` groups, no name is reported unknown.

### liberty/duplicate-cell {#duplicate-cell}

A cell is declared twice in one file. The first declaration is the one used and checked; the finding is at the second and gives the first as a related location.

## Library diff {#liberty-diff}

```
lintcrux liberty-diff old/hd_tt.lib new/hd_tt.lib
lintcrux liberty-diff old/ new/ --fail-on-change
lintcrux liberty-diff old/hd_tt.lib new/hd_tt.lib --json
```

`<old>` and `<new>` are two Liberty files, or two directories whose Liberty files are paired by file name; only the top level of each directory is searched, so name the directory that holds the files (a PDK release keeps them in subdirectories), and a file with no partner is reported. For each pair it lists:

- library units that changed (`time_unit`, `capacitive_load_unit`, `leakage_power_unit`), first;
- cells removed and added;
- for each cell in both: pins and buses added, removed, or with a changed direction or range (and the pins declared inside a bus or bundle in both releases); `pg_pin`s added, removed, or with a changed `pg_type`; functions that compute a different truth table; `dont_use`; area; leakage.

Leakage is compared in watts after each file's `leakage_power_unit`, so `1.5` at `1nW` and `1500` at `1pW` are the same leakage and a unit change is listed once, at library level. `cell_leakage_power` is compared when both releases have it, and each `leakage_power` group by its `when` condition and `related_pg_pin`. Area has no unit in Liberty and is compared as written. Numbers are compared as numbers, so `28.5376` and `28.537600` are equal; any real change is listed with old, new and the relative change.

It exits `0` whether or not anything changed, `1` with `--fail-on-change` when anything did (an unpaired file counts), `65` when a file cannot be read or neither directory holds a Liberty file at its top level, and `64` for a usage error. With `--json` it writes the same document envelope as every other command (see [Command line](cli/invocation.md#json-output)), command `liberty-diff`, with each change's kind, cell, pin, old and new values and the line of each in its file.
