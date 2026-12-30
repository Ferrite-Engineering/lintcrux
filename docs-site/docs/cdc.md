# Clock-domain crossings

A signal that crosses from one clock domain to another can be sampled while it is still changing. The receiving flop then settles to an unpredictable value, or, on a bus, to a mixture of old and new bits that never existed anywhere in the design. Simulation almost never shows you this. It is the classic bug that passes every regression and fails in the lab.

LintCrux analyzes crossings **structurally**, from the elaborated netlist, and reports them as ordinary violations from the `cdc` engine. They land in the same table as your Verilator and Verible findings, and filter, waive, baseline and export to SARIF the same way.

!!! note "Structural CDC lint, not sign-off CDC"
    This is worth being blunt about, because the industry term is overloaded. LintCrux finds and classifies crossings from design structure. It is not a sign-off tool: there is no formal proof and no reset-domain analysis, and its reconvergence check (from LintCrux 2.1, in open core) follows a synchronized signal through logic to the next flop only. Use it to find the crossings you did not know you had and to keep new ones from landing, not to sign a tapeout.

## The rules {#rules}

| Rule | Severity | Tier | What it means |
|---|---|---|---|
| `cdc/unsync-single-bit` | Warning | Open core | A single bit crosses with no synchronizer. The destination flop can go metastable. |
| `cdc/unsync-multi-bit` | Error | Open core | A bus crosses with no synchronizer. Worse than the single-bit case: the destination can latch a mix of old and new bits: a value that never existed in the source domain. |
| `cdc/combo-in-sync` | Error | Open core | Combinational logic sits between the two flops of a synchronizer. The chain no longer provides the settling time it exists for, and it still looks like a synchronizer to a reviewer. |
| `cdc/per-bit-sync-bus` | Error | Open core | From LintCrux 2.0. A bus "synchronized" with a separate two-flop chain per bit. See below: this one deserves its own section. |
| `cdc/mixed-domain-logic` | Error | Open core | From LintCrux 2.1. Combinational logic in front of a flop takes inputs from clock domains that are asynchronous to each other (the flop's own domain counts). It can glitch, and the flop can capture a value no domain drove, whatever follows it. One finding per flop, naming every source and clock. See [below](#pins). |
| `cdc/logic-before-sync` | Error, or Warning for a lone inverter | Open core | From LintCrux 2.1. A crossing reaches the first stage of its synchronizer through combinational logic, which can glitch into a pulse the source never sent. A lone inverter cannot glitch and is a warning; in [strict mode](#strict) it is an error too. |
| `cdc/reconvergence` | Warning | Open core | From LintCrux 2.1. Signals synchronized separately from one clock domain are combined in the other. Each synchronizer settles on its own, so they can arrive in different cycles. See [below](#reconvergence). |
| `cdc/async-reset-from-logic` | Warning | Open core | From LintCrux 2.1. A flop's asynchronous set, reset or clear is driven through logic rather than straight by a flop or a port, so a glitch on that logic sets or clears the flop at a time no clock edge decides. An inverter or a buffer is allowed; a [held test pin](#held-test-pins) counts as a constant. See [below](#async-reset). |
| `cdc/missing-async-reg` | Warning | Open core | From LintCrux 2.1, [strict mode](#strict) only. A synchronizer stage does not carry the `ASYNC_REG` attribute. |
| `cdc/reviewed-crossing` | Note | <span class="tier tier-pro">Pro</span> | An unprotected crossing that a `cdc.yaml` `waive:` rule covers. Reported as a note carrying the rule's `reason`, in place of the error or warning, so an accepted crossing stays visible rather than vanishing. See [below](#cdc-yaml). |
| `cdc/elaboration-failed` | Error | Open core | Yosys could not elaborate the design, so nothing was analyzed. The headless binary exits `3` on it. |
| `cdc/unsupported-sources` | Error | Open core | The design includes VHDL; CDC refuses to analyze a partial design. The headless binary exits `3` on it. |
| `cdc/needs-slang-frontend` | Error | Open core | From LintCrux 1.2. The design uses SystemVerilog packages, the Yosys in use has no yosys-slang frontend, and its built-in reader refused the design, so nothing was analyzed. Names the package and how to get yosys-slang. The headless binary exits `3` on it. See [below](#systemverilog). |
| `cdc/summary`, `cdc/analysis-note` | Note | Open core | What was analyzed, and anything the analysis could not do: reported even on a clean design. See [below](#summary-note). |

The CDC engine works out clock domains from the netlist alone and needs no timing constraints. From LintCrux 2.1, checks against the project's SDC or XDC clocks (a register no declared clock reaches, a register whose clock has no driver, a clock multiplexer built in logic, a `BUFGMUX` with an undeclared input or without exclusive clocks, a register two unrelated clocks reach) are the `constraints` engine's: see [Clock coverage](pin-constraints.md#clocks).

## The fix that looks careful and is not {#per-bit}

Put an 8-bit bus through a two-flop synchronizer on every bit. Each bit is now individually protected against metastability. Every warning goes quiet. It looks like the diligent thing to do, and it is **more dangerous than leaving the bus alone**.

The eight chains resolve independently. Bits that changed together in the source domain can land in different destination cycles, so the receiver reads a value that was never present anywhere. That is the same incoherence as an unsynchronized bus: except now there is no warning left to notice it, and the code passes review.

LintCrux recognizes this shape in order to *reject* it, in open core and in Pro alike. Use a handshake or an asynchronous FIFO instead.

An asynchronous FIFO's own pointer is the one bus that is synchronized bit by bit on purpose, and correctly: it is gray-coded, so only one bit changes per step and a bit caught mid-change leaves the receiver holding the old pointer or the new one. LintCrux treats a crossing as a gray-coded pointer when its net name contains `gray` as a whole word (`wptr_gray`, `gray_next`), and does not report it. The match is deliberately narrow, because it silences a finding: a bus named `grayscale_pix` that crosses with no synchronizer is still reported as `cdc/unsync-multi-bit`. A gray-coded pointer whose name does not say so is reported as a per-bit synchronized bus; name the net so that it does.

## Each flop pin, and the logic in front of it {#pins}

A flop has more than one way in. LintCrux traces the data input, and the select of the flop's own synchronous reset and enable, each on its own, back through one level of logic to the registers that drive it. A foreign register on any of them is a crossing.

From LintCrux 2.1, two more things are reported about that logic:

- **Logic that mixes clock domains** (`cdc/mixed-domain-logic`). `r <= a_clk_a & c_clk_c;` in a `clk_b` flop, or `r <= a_clk_a ^ b_clk_b;`, is one finding at the flop, naming each source and its clock. A synchronizer after the flop would not help: the glitch happens before it. Synchronize each signal into one domain first, then combine them.
- **Logic before a synchronizer** (`cdc/logic-before-sync`). `s1 <= a & b; s2 <= s1;` is a synchronizer that captures the output of a gate rather than a flop of the source domain. Register the value in its own domain first. `s1 <= ~a;` is reported as a warning: an inverter cannot glitch, but the synchronizer still no longer samples a flop.

**Upgrading from LintCrux 2.0.** Mixed-domain logic is reported in place of the finding 2.0 gave the same flop. A crossing through logic that also reads another clock domain, the flop's own included (`r <= foreign & local_state;`, `cnt <= cnt + foreign_inc;`), was `cdc/unsync-single-bit` (or another `cdc/unsync-*` rule) in 2.0 and is `cdc/mixed-domain-logic` from 2.1, with a new message. On unchanged code, a baseline set with 2.0 then shows one new finding and one fixed finding for that flop, and a waiver written for the `cdc/unsync-*` rule no longer covers it, so a run with `--fail-on-new-violations` fails after the upgrade. Review those flops, then refresh the baseline and move the waivers to `cdc/mixed-domain-logic`.

## Top-level inputs {#inputs}

A top-level input is driven from outside the design, so the netlist cannot say which clock, if any, it changes on. A UART `rx` pin changes whenever the far end sends; an enable driven by a flop of the same clock upstream changes on that clock. From LintCrux 2.1, every top-level input that a flop samples (into its data input, or the select of its own synchronous reset or enable, directly or through one level of logic) is decided in this order:

1. **Declared asynchronous.** Named in the project's `cdc` options, or with `--cdc-async-input` for one run, or in Pro in `cdc.yaml` (see [below](#cdc-yaml)):

    ```json
    "perEngineOptions": {
      "cdc": { "asyncInputs": ["rx", "gpio_*"] }
    }
    ```

    `*` and `?` match as in a glob, so `["*"]` declares every input. A name that matches no input is reported as a `cdc/analysis-note`, so a typo does not look like a declaration that worked.

2. **Declared synchronous.** A project SDC or XDC file gives the input a `set_input_delay -clock` on every bit (`get_ports rx`, `get_ports {din[*]}`, every index of the bus listed by its declared range, a glob on the port name, or `all_inputs`). A delay on some bits only, on pins, or through `-of_objects` or a filter does not count. When an input is declared both ways, the asynchronous declaration wins and a `cdc/analysis-note` says so.

3. **Inferred asynchronous.** Every flop that samples the input, through any of its bits, directly or through logic, is the first flop of a synchronizer: a flop whose output feeds only a second flop of the same clock. Writing a synchronizer is how a design says an input is asynchronous, so LintCrux takes it at its word. If any other flop samples the input (a register in use, or a synchronous reset or enable), the input is not inferred, because a design that uses an input directly is treating it as synchronous somewhere; declare it if it is asynchronous.

4. **Otherwise synchronous** to the flops that sample it, as every input was before 2.1.

A port that clocks a flop is a clock, not an input, and a port that reaches only asynchronous reset pins is reset-domain territory, which this analysis does not cover.

Each bit of an asynchronous input is a crossing source in a clock domain of its own, named `async:rx`, or `async:din[3]` for one bit of a wider port, counted from its least significant bit. The domain is asynchronous to every clock and to every other input, so the rules above apply to it unchanged: a flop that samples it with no synchronizer is `cdc/unsync-single-bit`, logic in front of its synchronizer is `cdc/logic-before-sync`, and logic that combines it with a flop of the design (a loopback multiplexer such as `lb ? tx_q : rx`) is `cdc/mixed-domain-logic`. The bits of one port are separate sources because nothing in the netlist says they change together: a bank of GPIO pins, each synchronized on its own, is correct and reports nothing, and an asynchronous bus captured with no synchronizer is one `cdc/unsync-single-bit` per bit, never `cdc/per-bit-sync-bus` or `cdc/unsync-multi-bit`. If a bus at a port carries one value, qualify it with a synchronized strobe, as for a handshake.

What the analysis cannot see is an asynchronous input that reaches no synchronizer at all: it is treated as synchronous until you declare it. The summary note says how each input was treated (see [below](#summary-note)), and its `raw.inputs` field lists every input with `declared`, `inferred`, `constraint` or `assumed`. An input whose only use is a two-flop delay line (`in_d1 <= in; in_d2 <= in_d1;`) looks like a synchronizer and is inferred asynchronous; its crossing is a protected chain and adds no finding, unless strict mode asks it for `ASYNC_REG`, and it counts in the summary note. A `set_input_delay` on it in the project's SDC or XDC file marks it synchronous. An input that also has any other use (`valid_d1 <= valid; valid_d2 <= valid_d1;` next to `if (valid) ...`) is not inferred, so its delay line stays a pipeline and nothing changes from 2.0. For the same reason, an input that has a synchronizer and is also used raw is treated as synchronous until you declare it.

**Upgrading from LintCrux 2.0.** A design with an input that only synchronizers sample, such as a synchronizer module linted as the top, or an input whose only use is a two-flop delay line, now counts that crossing: its summary note changes, and the `only 1 clock domain(s) found` note goes away. On unchanged code, a baseline set with 2.0 shows one new note and two fixed ones for that run. Refresh the baseline after checking the new findings, if any.

## Strict mode {#strict}

Strict mode asks every synchronizer to say it is one. Turn it on for a run with `--cdc-strict`, or for the project:

```json
"perEngineOptions": {
  "cdc": { "strict": true }
}
```

In strict mode:

- every synchronizer with a stage that does not carry `ASYNC_REG` (`(* ASYNC_REG = "TRUE" *)` on the declaration) is a `cdc/missing-async-reg` warning naming the unmarked stages. The stages are the ones the synchronizer is recognized by: the two flops of a two-flop chain, and in Pro every flop of a longer chain;
- an inverter before a synchronizer is an error, like any other logic.

In Pro, a crossing named in a `cdc.yaml` handshake (its `request`, `acknowledge` or `data` net) counts as marked: the declaration already says it is intended. The summary note says when a run was strict.

## Reconvergence {#reconvergence}

Two flags synchronized separately and then combined:

```verilog
always_ff @(posedge clk_b) begin xm <= x_a; xs <= xm; ym <= y_a; ys <= ym; end
always_ff @(posedge clk_b) both <= xs & ys;
```

Each synchronizer is correct on its own. But if `x_a` and `y_a` change on the same `clk_a` edge, one can arrive a `clk_b` cycle before the other, and for that cycle `both` holds a combination `clk_a` never had. LintCrux follows the output of each synchronizer through combinational logic to the next flops of the destination domain, and reports `cdc/reconvergence` at a flop that combines two or more signals synchronized from the same source domain, naming them. The bits of one gray-coded pointer count as one signal. The walk follows at most eight stages of a chain and 4096 net bits of logic after it; when it stops there rather than at a flop, a `cdc/analysis-note` names the synchronizer. Synchronize the signals together (as one bus through a handshake or a FIFO), or qualify one with the other.

## Asynchronous resets driven by logic {#async-reset}

From LintCrux 2.1, LintCrux follows every asynchronous set, reset and clear pin back through combinational logic to the first flop or port, and reports `cdc/async-reset-from-logic` at a flop whose pin is driven by logic that can glitch: logic with two or more inputs that change. Nothing filters a glitch on an asynchronous pin, so two inputs changing in the same cycle can clear the flop at a moment no clock edge chose. The check runs on a design with one clock too.

```systemverilog
assign clr1_n = ~(fa & fb);          // reported: logic of two flops
always_ff @(posedge clk or negedge clr1_n) ...

assign rst5 = ~rst_n_sync;           // not reported: an inverter
always_ff @(posedge clk or posedge rst5) ...

assign clr3_n = rst_n_sync | test_mode;   // reported unless test_mode is held
always_ff @(posedge clk or negedge clr3_n) ...
```

The finding names the net on the pin and the flops and ports it is computed from. An inverter or a buffer cannot glitch and is allowed, as Vivado's `report_methodology` check LUTAR-1 allows it, and so is a gate whose other inputs are constants. A pin driven straight by a flop, a port or a reset synchronizer's output is not reported.

### Held test pins {#held-test-pins}

A reset synchronizer with a test bypass (`rst_n_sync | test_mode`) combines a flop and a port, so it is reported until LintCrux is told the port is held during test. Declare it in the project:

```json
"testModePins": { "test_mode": 0 }
```

or for one run with `--test-mode test_mode=0` (`--test-mode test_mode` holds it at 1), or with `set_case_analysis 0 [get_ports test_mode]` in an SDC or XDC file the project lists under `constraintFiles`. A held pin is a constant, so the logic it decides is no longer logic, and the summary note lists the pins held. A held pin that is not an input port of the top module is said in a `cdc/analysis-note`. The [checkrtl engine](projects-and-engines.md#checkrtl) is passed the same pins as `-testmode`, so both engines report the same flops, and when both report one it is one row.

## What open core does, and what Pro adds {#tiers}

Open core resolves each register's clock to the literal net driving it, and treats every distinct clock net as asynchronous to every other. That is the safe setting: it cannot miss a crossing. It also means a clock that passes through a buffer, an enable gate or a divider looks like a *different* clock on the far side, so every register behind it lands in a domain that does not really exist. On a design with one gated clock, a handful of real crossings can become hundreds of reported ones. In open core, protection is a two-flop chain, in the same destination domain, whose first flop feeds nothing else; a gray-coded pointer through such chains is recognized too, and so is the per-bit bus above.

**Pro traces the clock tree**, and this needs nothing from you: no constraints file, no configuration. It follows buffers and inverters, picks the clock-like input of a gate or mux, and walks through a divider flop to the clock that drives it. One oscillator behind three different clock nets is recognized as one domain.

| Capability | Open core | Pro |
|---|---|---|
| Find every crossing; single/multi-bit classification | ✓ | ✓ |
| Two-flop synchronizer recognition; `combo-in-sync` | ✓ | ✓ |
| Findings in the unified table, with waivers, baselines, trends and SARIF | ✓ | ✓ |
| Clock-tree tracing through buffers, gates, muxes and dividers | – | ✓ |
| `cdc.yaml` constraints: declared clocks, synchronous groups, reviewed crossings, handshakes | – | ✓ |
| Handshake-qualified buses | – | ✓ |
| Gray-coded pointers recognized by name (from 2.0) | ✓ | ✓ |
| `cdc/per-bit-sync-bus` (from 2.0) | ✓ | ✓ |
| Mixed-domain logic, logic before a synchronizer, reconvergence (from 2.1) | ✓ | ✓ |
| Asynchronous set, reset and clear driven by logic; held test pins (from 2.1) | ✓ | ✓ |
| Strict mode: `ASYNC_REG` on every synchronizer (from 2.1) | ✓ | ✓ |
| Strict mode: a declared handshake counts as marked (from 2.1) | – | ✓ |
| Asynchronous top-level inputs: inferred from a synchronizer, declared with `asyncInputs` or `--cdc-async-input`, synchronous by `set_input_delay` (from 2.1) | ✓ | ✓ |
| Asynchronous top-level inputs declared in `cdc.yaml` (from 2.1) | – | ✓ |
| `cdc.yaml` passed to checkrtl as its waivers (from 2.1) | – | ✓ |
| N-flop chains (three or more stages) | – | ✓ |

## The `cdc.yaml` constraints file <span class="tier tier-pro">Pro</span> {#cdc-yaml}

Some things are simply not in the netlist. Two clocks fed from the same external PLL look unrelated to any structural analysis. So does the pairing between a request line and the bus it qualifies. Put `cdc.yaml` in the directory that holds the project's first Verilog or SystemVerilog source file (a VHDL source never reaches the CDC analysis, so a `cdc.yaml` beside one, or in a project root that holds no source, is not read): the desktop app and the `lintcrux_pro` command line read it identically, because a CDC gate that only works with a window open is not a gate.

```yaml
# Clocks, and how they relate.
clocks:
  - name: clk_sys
  - name: clk_div2
    derived_from: clk_sys     # a divided clock is synchronous to its source
  - name: clk_usb

# Clocks that share a source but whose relationship the netlist cannot show.
synchronous_groups:
  - [clk_sys, clk_pll_b]

# Crossings you have reviewed and accepted.
waive:
  - from: clk_sys
    to: clk_usb
    net: cfg_static
    reason: "written once at boot, before clk_usb leaves reset"

# A bus that crosses unsynchronized on purpose, qualified by a synchronized request.
handshakes:
  - request: req
    acknowledge: ack
    data: [payload]

# Top-level inputs that are asynchronous to every clock (from LintCrux 2.1).
async_inputs: [uart_rx, gpio_*]
```

`async_inputs` adds to the project's `asyncInputs` option (see [Top-level inputs](#inputs)); a name that matches no input is a `cdc/analysis-note` naming `cdc.yaml`. A `waive` entry without `net` covers the whole domain pair, and `*` in `from` or `to` matches any clock. The names are the clock nets as the analysis names them, which is what the `cdc/summary` note lists and what the finding's message shows.

A crossing a `waive` rule covers is not dropped. It is reported as a `cdc/reviewed-crossing` **note** carrying the rule's `reason`, at the same position and with the same cross-probe fields as the error it replaces, and the summary note counts it separately (`2 unsafe, 1 reviewed`). An accepted crossing that disappeared from the table would be indistinguishable from one the analysis never found; a reviewer six months later should see both the crossing and why it was accepted. A rule covering a crossing the analysis already recognizes as protected changes nothing: the structural answer is the more informative one.

!!! note "Two rules the parser enforces on purpose"
    **`reason:` is mandatory** on a waive rule, and a rule without one is dropped with an error. An unexplained waiver is indistinguishable from a mistake six months later, and a constraints file full of them is how a CDC process quietly stops meaning anything.

    **A declared handshake is not taken on trust.** LintCrux checks that the named request is *itself* synchronized before honoring the declaration. Otherwise one line of YAML could silence a genuine hazard, and would look like a legitimate constraint to everyone who read it afterwards.

Everything else is lenient: a malformed entry is reported and skipped, and the rest of the file still applies. A single typo must not take your next run from twelve findings to four hundred.

### The same file for checkrtl, from LintCrux 2.1 {#checkrtl}

When the project also runs the [checkrtl engine](projects-and-engines.md#checkrtl), LintCrux Pro passes the same `cdc.yaml` to it as a checkrtl waiver file (`-waivers`), so the intent is written once and both engines read it:

| In `cdc.yaml` | What checkrtl gets |
|---|---|
| A `waive:` rule | A waiver for its crossings (`cdc`, and `cdcbus` for a bus synchronized bit by bit) from `from` to `to`, on the register `net` names when it names one, with the rule's `reason`. `*` in `from` or `to` is left out, which matches any clock. |
| A handshake | A waiver for each `data` net, for checkrtl's `qualified` crossing only: the register that captures the data loads under an enable synchronized from the data's clock. A data crossing without such an enable stays an error in both engines. |
| `synchronous_groups` and `derived_from` | A waiver each way between every two clocks the file calls synchronous. |

A crossing checkrtl waives this way is reported as a `checkrtl/reviewed-crossing` note carrying the reason, beside the CDC engine's `cdc/reviewed-crossing` note for the same register. A clock or net name with `*`, `?`, `[` or `\` is not passed, because checkrtl would read it as a pattern and accept crossings the CDC engine does not; a `checkrtl/intent-not-passed` note names the rule, and the crossings it names stay findings. Below Pro, nothing is passed: after a run in which checkrtl ran without the file, the withheld-capabilities banner says that `cdc.yaml` was not passed to checkrtl, `lintcrux_pro` says it on stderr and in its `--json` document, and the open-core `lintcrux --json` document says it too.

## Every run says what it analyzed {#summary-note}

A clean design produces no findings, and an empty table is indistinguishable from "the engine did not run", "no top module resolved", or "the whole design collapsed to one clock domain". So every CDC run that elaborates emits a `cdc/summary` note:

```
CDC analyzed 3 clock domain(s) (generated clock (clocking.v:24), clk, div2)
and found 0 crossing(s), 0 unsafe.
```

It is a *note*, so it stays out of an error-and-warning filter, and it means a clean run is self-evidently a clean run. When a `cdc.yaml` `waive:` rule accepted a crossing, the count says so (`… 3 crossing(s), 0 unsafe, 1 reviewed.`), so a run that is clean because of a review reads differently from one that is clean by construction. From LintCrux 2.1, a run that reports one of the 2.1 rules, or runs in strict mode, adds the findings by rule (`Findings by rule: 4 cdc/unsync-single-bit, 2 cdc/mixed-domain-logic.`); a run with none of them keeps the sentence above word for word, so a baseline set before 2.1 still matches it. When a top-level input is asynchronous, or the run declares one asynchronous, the note adds how inputs were treated:

```
Top-level inputs: 3 asynchronous (`rx`, `rx2` and `rx3`, inferred from a
synchronizer), 1 treated as synchronous to the flops that sample it. Declare
an asynchronous input with the cdc asyncInputs option or --cdc-async-input.
```

A run where every input was treated as synchronous, and none is declared asynchronous, keeps its earlier words for the same baseline reason, also when the project's SDC or XDC files give inputs a `set_input_delay`; the note's `raw.inputs` field lists every input either way. Anything the analysis could not do (a register whose clock it could not resolve, a design that elaborated to a single domain) arrives alongside it as `cdc/analysis-note` rather than being silently dropped.

## Running it {#running}

CDC is registered like any other engine: it runs when `enabledEngineIds` is empty or lists `cdc`, and `--engine cdc` selects it on the command line. It drives Yosys to elaborate the whole design (`flatten`, without `opt`), so it needs `yosys` (on `PATH`, or wherever the **Yosys check** entry in `Settings → Engines` or `--yosys-path` points) and you should set `topModule` so the design elaborates from the right root. Findings carry the **destination** register's source position, that is where the unsafe sample happens and where a fix goes, with the driving register attached as a related location, so you can see both ends of the crossing.

Each source is read under the language the project resolved for it (its declared language, else its extension), so a SystemVerilog file gets `read_verilog -sv` and a Verilog file does not, and the project's include paths and defines are passed, the same as for the Yosys check engine. Yosys runs from the project root, so a relative path in `$readmemh` or `$readmemb` resolves against it wherever LintCrux was started from. A design whose memory images live in another directory names it with `workingDirectory` under `perEngineOptions.cdc` (see the [project file reference](reference/project-file.md)).

!!! warning "SystemVerilog designs that use packages (LintCrux 1.1)"
    The CDC path reads SystemVerilog with Yosys's built-in `read_verilog -sv`, which covers the synthesizable subset but not the whole language. Package scoping (`pkg::Name`), `void` functions and some other constructs stop it with a syntax error, so a design built on packages, among them OpenTitan, Ibex and CVA6, does not elaborate under `cdc` today and returns `cdc/elaboration-failed` with no crossings. The Verilator, Verible and Slang engines are not affected. A SystemVerilog front end for the CDC path is planned; until it lands, CDC analysis is limited to designs that stock Yosys can read.

From LintCrux 1.2, SystemVerilog that uses packages elaborates when the Yosys in use includes yosys-slang: see [below](#systemverilog).

Without a runnable `yosys`, CDC is reported like any other missing engine: **Binary not available** on the desktop, and exit `3` from the headless binary unless you pass `--allow-missing-engines`. A Yosys run that times out, that could not be started with your source list (a path containing a double quote, for instance), or that exits without writing its netlist marks the engine **Failed** instead: also exit `3`, and not something `--allow-missing-engines` tolerates. `cdc/elaboration-failed` is reserved for a design Yosys ran on and rejected with a non-zero exit. It still means nothing was analyzed, so the headless binary exits `3` for it as well: a CI job never reads an unelaborated design as clean.

!!! note "Whole-design analysis"
    A crossing is a relationship between two places, so CDC has no incremental mode: re-analyzing one changed file in isolation would answer a different question. It runs over the whole design every time, and is never served from the Pro lint cache: the cache keys on the engine binary's version, which for CDC is Yosys', so a cached result could not be invalidated by a LintCrux update *or* by you editing `cdc.yaml`. One extra Yosys invocation is the right price for constraint edits that actually take effect.

## SystemVerilog through yosys-slang, from LintCrux 1.2 {#systemverilog}

From LintCrux 1.2, when the Yosys that CDC runs includes the yosys-slang frontend, CDC reads the design's SystemVerilog with `read_slang` instead of `read_verilog -sv`. yosys-slang reads the language, packages included. The [OSS CAD Suite](https://github.com/YosysHQ/oss-cad-suite-build)'s Yosys has it built in; Homebrew's Yosys does not. Point **Settings > Engines > Yosys check** (or `--yosys-path`) at the suite's `bin/yosys`. A design with no SystemVerilog file is read with the built-in reader, as before, and the `cdc/summary` note says when yosys-slang read the design.

CDC reads with `--single-unit` (macros cross files, as they do in one `read_verilog`), `--top` with the project's `topModule`, `--ignore-initial` (initial blocks and declaration initializers describe simulation start-up, not structure) and `--ignore-assertions` (CDC reads no assertion). Set `topModule`: without it, yosys-slang elaborates every module in the file list, including ones the top never instantiates. yosys-slang names each file relative to the directory Yosys ran in; CDC turns every position back into the project's own path, so waivers and baselines written against a finding keep matching it.

Measured with the OSS CAD Suite of 2026-10-21 on the three designs named in the LintCrux 1.1 note above:

| Design | Top | Result |
|---|---|---|
| CVA6 v5.3.0 core (`core/Flist.cva6`, `cv64a6_imafdc_sv39`) | `cva6` | Elaborates (about 69,000 cells) |
| Ibex | `ibex_core` | Elaborates (about 11,000 cells) |
| Ibex | `ibex_top` | Refused by yosys-slang: a declaration initializer that reads a net (`ibex_top.sv` lines 659 and 660, "reading net state during design initialization unsupported"). `--ignore-initial` does not remove it. Analyze from `ibex_core` |
| OpenTitan `earlgrey_1.0.0` | `chip_earlgrey_asic` | Elaborates with `rglts_pdm_3p3v`, an analog regulator's behavioral model, read as a black box (`blackboxedModules` under `perEngineOptions.cdc`, see the [project file reference](reference/project-file.md)). The flattened netlist is about 739,000 cells and 840 MB of JSON. See [design size](#design-size) for the memory and time the whole run took |

When the Yosys in use has no yosys-slang and its built-in reader refuses a design that declares or imports a package, CDC reports one `cdc/needs-slang-frontend` error, at the first package declaration or import, naming the package and how to get yosys-slang, in place of `cdc/elaboration-failed`. A design that yosys-slang itself refuses is `cdc/elaboration-failed`, and the message says yosys-slang read it.

## Design size, from LintCrux 1.2 {#design-size}

CDC flattens the whole design, so the netlist it reads grows with the chip. From LintCrux 1.2, Yosys writes that netlist to a temporary file and CDC reads it a piece at a time, keeping only the top module and the parts of it the analysis uses. LintCrux 1.1 held the whole JSON document in memory and decoded it in one go, which on OpenTitan earlgrey took 5 GB before the analysis started.

Measured from LintCrux 1.2 on a Mac mini with an Apple M4 Pro and 64 GB of memory, with the Yosys of the OSS CAD Suite of 2026-10-21, for the open-core analysis and for the Pro analysis (clock-tree tracing and the further synchronizer idioms):

| Design | Cells after `flatten` | Netlist JSON | Yosys peak memory | CDC peak memory, open core | CDC peak memory, Pro | Whole run, open core | Whole run, Pro |
|---|---|---|---|---|---|---|---|
| Ibex `ibex_core` | about 11,000 | 10 MB | 0.1 GB | 0.3 GB | 0.4 GB | under 1 second | under 1 second |
| CVA6 v5.3.0 core (`cva6`) | about 69,000 | 113 MB | 1.3 GB | 0.6 GB | 0.6 GB | 5 seconds | 5 seconds |
| OpenTitan earlgrey (`chip_earlgrey_asic`) | about 739,000 | 840 MB | 5.4 GB | 2.3 GB | 2.4 GB | 85 seconds | 43 seconds |

Yosys finishes and exits before CDC reads its output, so the two peaks do not add up: the larger one is what the machine needs. On earlgrey the open-core analysis found 57 clock domains and 975 crossings, 156 of them unsafe, with the rule that every distinct clock net is its own domain (see [above](#tiers)). The Pro analysis found the same 57 clock nets and traced most of them to a shared clock, leaving 243 crossings, 107 of them unsafe (22 of those are per-bit synchronized buses). With fewer crossings to classify, the Pro run is the shorter one. Ibex `ibex_core` and the CVA6 core each run on one clock, so neither analysis has a crossing to classify there.

The Pro figures are without a `cdc.yaml`. On earlgrey, a `cdc.yaml` declaring two handshakes and a `waive:` rule took the Pro run to 50 seconds and 2.5 GB.

These are the designs measured, not a limit. A larger design, or one with more or wider registers, needs more.
