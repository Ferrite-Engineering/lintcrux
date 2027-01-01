# Rule database

The rule database lives at `lib/data/rules/<engineId>.json` in the
LintCrux source tree, one file per engine. Each file lists engine-local
rule ids with a default severity and optional tags, plus a help link: a
per-rule `helpUrl`, or a file-level `helpBaseUrl` that LintCrux turns
into `<helpBaseUrl>#<rule id>`.

The desktop inspector renders the rule metadata from the database, tags become chips and the help URL becomes a **Learn more** link, and
the Rules panel and the `Settings → Engines` severity-override list are
built from it. A violation whose rule is not in the database still
shows the engine's own message; it just has no tags or link.

| File | Rules | Source of the ids |
| --- | --- | --- |
| `verilator.json` | 124 | Verilator warning codes, checked against 5.050 |
| `verible.json` | 61 | `verible-verilog-lint --generate_markdown` |
| `slang.json` | 246 | slang 11.0 `-W` warning names |
| `svlint.json` | 160 | `svlint --example` on 0.9.5, and from 2.1 `parse-limitation`, LintCrux's own note for a file svlint could not parse and another engine did. See [Svlint parse limitations](../projects-and-engines.md#svlint-parse-limitation) |
| `ghdl.json` | 38 | `ghdl help-warnings` on 6.0.0 and 5.1.1 |
| `yosys.json` | 17 | LintCrux's own ids: Yosys does not name its checks. From 1.2 this includes `frontend-failed` and `check-not-run`, which report a run that stopped before the check pass, and `unknown-port`, `unknown-parameter`, `module-not-found`, `bad-parameter-value` and `module-redefinition` for the design errors that stop it |
| `cdc.json` | 15 | First-party CDC rules: every id the CDC engine emits (five more from 2.1) |
| `constraints.json` | 21 | From 1.2: first-party constraint rules, every id the `constraints` engine emits for pin files (`.pcf`, `.lpf`, `.cst`, and from 2.1 `.ccf`), with eleven more from 2.1 for SDC and XDC timing files, each checked against the elaborated design. See [Pin constraints](../pin-constraints.md) |
| `checkrtl.json` | 51 | From 2.1: the 45 rules of the checkrtl plugin, with their severities, from the rule table of its [docs/rules.md](https://github.com/chipsalliance/uhdm2rtlil/blob/8c22b051c01ec2b2c998ef508f7d88abe91a363b/src/plugins/checkrtl/docs/rules.md#rules) at commit `8c22b051`, each linking to that table; and LintCrux's own six: `summary`, `elaboration-failed`, `unsupported-sources` and `bad-option`, which report the run itself, `reviewed-crossing`, a crossing checkrtl waived, and `intent-not-passed` (Pro), a `cdc.yaml` rule that could not be passed to checkrtl. See [checkrtl](../projects-and-engines.md#checkrtl) |
| `netlist.json` | 13 | From 2.1: first-party netlist rules over the netlist Yosys elaborates, every id the `netlist` engine emits; all off until the project turns them on under `perEngineOptions.netlist.rules`. See [Netlist rules](../netlist-rules.md) |
| `liberty.json` | 13 | From 2.1: first-party Liberty rules, every id LintCrux's own checks of Liberty (`.lib`) libraries emit, each file on its own and each library's corners against the first. See [Liberty libraries](../liberty.md) |
| `gatelevel.json` | 6 | From 2.1: first-party gate-level rules, every id the gate-level netlist check emits against the run's Liberty cells. See [Gate-level netlists](../gate-level.md) |

The database is community-extensible: pull requests adding or
correcting rule metadata are welcome. `lib/data/rule_aliases.json`
alongside it maps retired rule ids to their current names (for example
`verilator/UNUSED` → `verilator/UNUSEDSIGNAL`).

## Rule ids are the engine's own vocabulary

A rule id must be exactly the identifier the engine emits, because that
is the key violations are looked up under. In practice that means the
engine's *option* name, not its internal diagnostic class name:

| Engine | Rule id spelling | How to enumerate |
| --- | --- | --- |
| Verilator | `UNUSEDSIGNAL` | `verilator --help` warning list |
| Verible | `no-tabs` | `verible-verilog-lint --generate_markdown` |
| Slang | `unused-variable` | `-W` option names; slang rejects unknown ones |
| Svlint | `style_semicolon` | `svlint --example` |
| GHDL | `unused` | `ghdl help-warnings` |
| Yosys | `undriven-wire` | the message-pattern table in `YosysCheckEngine` |

Everywhere else (the violation table, `severityOverrides`, sessions,
and the JSON / CSV / HTML exports) a rule id is namespaced by engine
(`verilator/UNUSEDSIGNAL`). SARIF output strips the prefix, because each
SARIF run already names its engine in `tool.driver.name`.

Several files carry a `verifiedAgainst<Engine>Versions` field naming the
releases their rule ids were checked against. Keeping those accurate matters beyond metadata: the curated
[rule profiles](project-file.md#rule-profiles) are validated against the
Verible file, and a rule name Verible does not have makes the engine
exit non-zero having linted nothing.

The check is mechanical for the engines that reject unknown names: pass
every id in the file back to the binary and see whether it complains:

```sh
# Slang: prints "unknown warning option '-Wfoo'" for anything it lacks.
slang -q $(jq -r '.rules[].id | "-W" + .' lib/data/rules/slang.json) empty.sv

# GHDL: exits non-zero with "unknown warning identifier: foo".
ghdl -a --warn-<id> empty.vhd
```
