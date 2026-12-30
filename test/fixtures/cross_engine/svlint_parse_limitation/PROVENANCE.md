# svlint parse limitation: recorded engine output

Captured output, not hand-written. Each `recorded/<case>/<engine>.txt` is
what one real engine printed for one source file, on the stream LintCrux's
engine adapter parses. The tests feed these lines through the real parsers
(`SvlintParser`, `VerilatorParser`, `SlangParser`, `VeribleParser`) to decide
whether an svlint `parse_error` becomes the `svlint/parse-limitation` note.

## Cases

| Case | Source | What it pins |
|---|---|---|
| `resetall_header` | `sources/m.sv` | svlint rejects a module header with two parameters after `` `resetall `` (sv-parser issue 89); Verilator, slang and Verible parse it. |
| `inside_generate_if` | `sources/t.sv` | svlint rejects `inside` in a generate-if condition (IEEE 1800 Annex A takes a `constant_expression` there); Verilator, slang and Verible parse it. |
| `syntax_error` | `sources/b.sv` | A real syntax error. Every engine rejects the file, so the svlint finding stays an error. |

The first two are the two cases of issue #64.

## Engines

macOS arm64, Homebrew builds, captured 2026-12-29.

```text
svlint 0.9.5
Verilator 5.052 2026-09-05 rev vUNKNOWN-built20260905
slang version 12.2.0+0
verible-verilog-lint v0.0-4084-gf3e4d98b
```

## Commands

Run with absolute source paths, from a scratch directory holding the three
sources and the `simsynth` rule set LintCrux hands svlint when a project has
no `.svlint.toml` (`lib/services/engines/svlint/svlint_default_ruleset.dart`):

```sh
svlint --config svlint-default.toml <dir>/<file>.sv          # stdout + stderr
verilator --lint-only -Wall [--top-module <top>] <dir>/<file>.sv   # stderr
slang --diag-json - --diag-abs-paths [--top <top>] <dir>/<file>.sv # stdout
verible-verilog-lint <dir>/<file>.sv                          # stdout + stderr
```

`--top-module m` and `--top m` for `m.sv`, `t` for `t.sv`, none for `b.sv`.
This Verible build has no `--lint_output=jsonline`, so the text form is what
LintCrux reads from it, as it is from every upstream release. Verilator's
`inside_generate_if` transcript is its report on stdout; its stderr was empty.

The capture directory's absolute path is replaced by `@ROOT@` in every file,
so no host path is committed; the tests substitute the directory they copy
the sources into. Nothing else was edited, including the column alignment
Verilator computed for the longer original path.

## Source RTL

`m.sv`, `t.sv` and `b.sv` were written for this fixture. The constructs in
`m.sv` and `t.sv` follow the reports on issue #64; they are not derived from
any third-party project.

SPDX: `CC0-1.0`
