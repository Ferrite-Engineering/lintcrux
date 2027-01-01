// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Generator for the engine-output parser corpus.
//
// Declares the case table in Dart, runs the **real** engine parser over
// each case's canned `output.txt`, and writes three files per case into
// both the `test/` tree (unit-test backbone) and the `verification/`
// mirror (release sign-off corpus) in one pass so they cannot drift:
//
//   <case>/cmdline.txt          the exact engine invocation (documentation)
//   <case>/output.txt           the canned engine output (parser input)
//   <case>/expected.sarif.json  the golden unified SARIF (parser output)
//
// A case captured from a real engine run over RTL of its own also writes
// that RTL (`<case>/<rtlFile>`), so the expected locations its tests assert
// can be read off the source they cite.
//
// Run from the lintcrux package root:
//
//   dart run tool/generate_engine_corpus.dart
//
// The golden test (`engine_golden_test.dart`) re-derives the SARIF from the
// committed `output.txt` and compares; a drift fails the test with a "run
// the generator" hint. Editing a case here + re-running is the supported
// way to refresh the goldens.
// The two adjacent-string lints assume prose. This file is a corpus of
// *captured engine output* — JSON one-liners and compiler diagnostics — split
// across source lines purely to stay inside the line limit. Joining them would
// mean unreadable 200-column literals; inserting the whitespace the second
// lint asks for would corrupt the JSON fixtures it fires on. The comma-omission
// bug `no_adjacent_strings_in_list` exists to catch is real, so this stays a
// file-level exemption rather than a rule disabled for all of tool/.
// ignore_for_file: no_adjacent_strings_in_list, missing_whitespace_between_adjacent_strings

import 'dart:convert';
import 'dart:io';

import '../test/services/engines/engine_corpus_support.dart';

/// One generated corpus case: a canned engine invocation + output, from
/// which the golden SARIF is derived by running the real parser.
class _Case {
  const _Case({
    required this.engineId,
    required this.name,
    required this.cmdline,
    required this.output,
    this.rtlFile,
    this.rtl = const <String>[],
  });

  final String engineId;
  final String name;
  final String cmdline;
  final List<String> output;

  /// The file name [rtl] is written under in the case directory, for a case
  /// whose [output] was captured from a real run over that RTL.
  final String? rtlFile;

  /// The RTL the engine ran over, one line per entry.
  final List<String> rtl;
}

/// The case table. Each case isolates one parser concern (a basic
/// diagnostic, multi-line continuation, path-with-spaces, Unicode
/// filename, residual ANSI, an unrecognized line surfaced as a
/// notification). Output strings are realistic, hand-trimmed engine
/// emissions.
const List<_Case> _cases = <_Case>[
  // ── Verilator (stderr text) ──────────────────────────────────────────
  _Case(
    engineId: 'verilator',
    name: 'unused_signal',
    cmdline: 'verilator --lint-only -Wall top.sv',
    output: <String>[
      "%Warning-UNUSEDSIGNAL: top.sv:42:13: Signal is not used: 'unused_sig'",
    ],
  ),
  _Case(
    engineId: 'verilator',
    name: 'multiline_continuation',
    cmdline: 'verilator --lint-only top.sv',
    output: <String>[
      '%Warning-WIDTH: alu.sv:88:7: Operator ASSIGNW expects 32 bits but got 16',
      '                              : ... In instance top.alu',
      '   88 |   assign y = a + b;',
      '      |            ^',
    ],
  ),
  _Case(
    engineId: 'verilator',
    name: 'path_with_spaces',
    cmdline: 'verilator --lint-only "a dir/sub mod.sv"',
    output: <String>[
      "%Warning-UNUSED: a dir/sub mod.sv:12:3: Bits of signal are not used: 'q'[7:4]",
    ],
  ),
  _Case(
    engineId: 'verilator',
    name: 'unicode_filename',
    cmdline: 'verilator --lint-only 日本語.sv',
    output: <String>[
      "%Warning-UNUSEDSIGNAL: 日本語.sv:5:1: Signal is not used: 'クロック'",
    ],
  ),
  _Case(
    engineId: 'verilator',
    name: 'ansi_color_tty',
    cmdline: 'verilator --lint-only top.sv',
    output: <String>[
      // Residual ANSI inside the message (the spawn layer sets NO_COLOR so
      // the `%Warning` prefix is never wrapped; the parser must still
      // tolerate escapes embedded in the captured message text).
      '%Warning-UNUSEDSIGNAL: top.sv:7:3: Signal is not used: '
          "\x1B[33m'tmp'\x1B[0m",
    ],
  ),
  _Case(
    engineId: 'verilator',
    name: 'unrecognized_line',
    cmdline: 'verilator --lint-only top.sv',
    output: <String>[
      '~~~ stray line matching no diagnostic pattern ~~~',
      "%Warning-UNUSEDSIGNAL: top.sv:9:3: Signal is not used: 'spare'",
    ],
  ),
  // Version-drift pair: the same violation reported under the
  // current rule name (`UNUSEDSIGNAL`) and the N-1 name (`UNUSED`). The
  // rule-alias table reconciles the two; `version_drift_test.dart` reads
  // these two outputs.
  _Case(
    engineId: 'verilator',
    name: 'drift_current',
    cmdline: 'verilator-5.x --lint-only cpu.sv',
    output: <String>[
      "%Warning-UNUSEDSIGNAL: cpu.sv:30:5: Signal is not used: 'tmp'",
    ],
  ),
  _Case(
    engineId: 'verilator',
    name: 'drift_nminus1',
    cmdline: 'verilator-4.x --lint-only cpu.sv',
    output: <String>[
      "%Warning-UNUSED: cpu.sv:30:5: Signal is not used: 'tmp'",
    ],
  ),

  // ── GHDL (stderr text) ───────────────────────────────────────────────
  //
  // GHDL puts NO space between the location and the severity word, and
  // echoes the offending source line verbatim (no `NN |` gutter). The
  // cases below use that real spelling — verified against GHDL 6.0.0 and
  // 5.1.1. The spaced, GCC-gutter form these cases used to carry has
  // never been emitted by any GHDL release we can run; the parser had
  // been written against it and therefore matched nothing at all.
  // `captured/ghdl_6_0_0_analyse/` holds the unedited real transcript.
  _Case(
    engineId: 'ghdl',
    name: 'unused_variable',
    cmdline: 'ghdl -a --std=08 --warn-unused design.vhd',
    output: <String>[
      'design.vhd:42:13:warning: variable "x" is never referenced [-Wunused]',
    ],
  ),
  _Case(
    engineId: 'ghdl',
    name: 'multiline_continuation',
    cmdline: 'ghdl -a --warn-hide adder.vhd',
    output: <String>[
      'adder.vhd:17:14:warning: declaration of "carry" hides signal "carry" '
          '[-Whide]',
      '    variable carry : std_logic;',
      '             ^',
    ],
  ),
  _Case(
    engineId: 'ghdl',
    name: 'path_with_spaces',
    cmdline: 'ghdl -a "my designs/top entity.vhd"',
    output: <String>[
      'my designs/top entity.vhd:3:1:error: entity "foo" not found',
    ],
  ),
  _Case(
    engineId: 'ghdl',
    name: 'unicode_filename',
    cmdline: 'ghdl -a --warn-unused café.vhd',
    output: <String>[
      'café.vhd:2:1:warning: signal "señal" is never referenced [-Wunused]',
    ],
  ),
  _Case(
    engineId: 'ghdl',
    name: 'unrecognized_line',
    cmdline: 'ghdl -a --warn-unused top.vhd',
    output: <String>[
      // GHDL's own failure summary carries no line number, so it is not a
      // diagnostic — it must surface as a notification, not be dropped.
      'top.vhd:9:3:warning: signal "spare" is never referenced [-Wunused]',
      'ghdl:error: compilation error',
    ],
  ),
  // Tolerance case: a build that *does* insert a space before the
  // severity (the separator is matched as `\s*`). No GHDL release we can
  // run emits this, so it is asserted as a parser capability only — see
  // `captured/ghdl_6_0_0_analyse/` for what real GHDL prints.
  _Case(
    engineId: 'ghdl',
    name: 'spaced_severity_tolerance',
    cmdline: 'ghdl -a --warn-unused legacy.vhd  # hypothetical spaced build',
    output: <String>[
      'legacy.vhd:7:2: warning: signal "q" is never referenced [-Wunused]',
    ],
  ),

  // ── Verible (JSON-line) ──────────────────────────────────────────────
  _Case(
    engineId: 'verible',
    name: 'basic_warning',
    cmdline: 'verible-verilog-lint --lint-output=jsonline top.sv',
    output: <String>[
      '{"path":"top.sv","line":12,"column":3,"rule":"no-tabs",'
          '"severity":"warning","message":"Use spaces, not tabs."}',
    ],
  ),
  _Case(
    engineId: 'verible',
    name: 'path_with_spaces',
    cmdline: 'verible-verilog-lint --lint-output=jsonline "a dir/mod x.sv"',
    output: <String>[
      '{"path":"a dir/mod x.sv","line":5,"column":1,"rule":"line-length",'
          '"severity":"warning","message":"Line too long"}',
    ],
  ),
  _Case(
    engineId: 'verible',
    name: 'unicode_filename',
    cmdline: 'verible-verilog-lint --lint-output=jsonline 日本語.sv',
    output: <String>[
      '{"path":"日本語.sv","line":2,"column":1,'
          '"rule":"explicit-parameter-storage-type",'
          '"severity":"warning","message":"パラメータ"}',
    ],
  ),
  _Case(
    engineId: 'verible',
    name: 'unrecognized_line',
    cmdline: 'verible-verilog-lint --lint-output=jsonline top.sv',
    output: <String>[
      '{"path":"top.sv","line":7,"column":2,"rule":"no-tabs",'
          '"severity":"warning","message":"tab found"}',
      'I am not JSON and not a text diagnostic either',
    ],
  ),
  // Upstream text mode — what a stock `verible-verilog-lint` release
  // actually prints (there is no `--lint_output` flag upstream). Column
  // RANGES and the `[Style: …] [rule]` double bracket are the norm; the
  // pre-2026-07-21 parser matched none of these lines and the engine
  // reported a clean run.
  _Case(
    engineId: 'verible',
    name: 'upstream_text_column_range',
    cmdline: 'verible-verilog-lint --ruleset all top.sv',
    output: <String>[
      'top.sv:8:24-42: Line length exceeds max: 100; is: 118 [line-length]',
      'top.sv:12:1-8: Use spaces, not tabs. [Style: tabs] [no-tabs]',
      'top.sv:31:3: Explicit parameter storage type recommended '
          '[explicit-parameter-storage-type]',
    ],
  ),

  // ── Slang (`--diag-json -`) ──────────────────────────────────────────
  //
  // The real payload is one pretty-printed JSON ARRAY, `location` is a
  // "file:line:column" STRING, and the rule id is `optionName` (slang's
  // `-W` name). These cases used to assert one-object-per-line with a
  // `location` object and a `slang::diag::` `code`, produced by a
  // `--json-diagnostics` flag that has never existed in slang — so JSON
  // mode parsed nothing. `captured/slang_11_0_0_*/` holds the unedited
  // real transcripts.
  _Case(
    engineId: 'slang',
    name: 'implicit_convert',
    cmdline: 'slang -q --diag-json - top.sv',
    output: <String>[
      '[',
      '  {',
      '    "severity": "warning",',
      '    "message": "implicit conversion from \'logic[7:0]\' to '
          '\'logic[3:0]\' changes value",',
      '    "optionName": "implicit-conv",',
      '    "location": "top.sv:20:9",',
      '    "symbolPath": "top"',
      '  }',
      ']',
    ],
  ),
  _Case(
    engineId: 'slang',
    name: 'path_with_spaces',
    cmdline: 'slang -q --diag-json - "a dir/m.sv"',
    output: <String>[
      // An error carries no `optionName` — it must still parse, as
      // slang/UNCLASSIFIED.
      '[',
      '  {',
      '    "severity": "error",',
      '    "message": "use of undeclared identifier \'foo\'",',
      '    "location": "a dir/m.sv:4:2",',
      '    "symbolPath": "m"',
      '  }',
      ']',
    ],
  ),
  _Case(
    engineId: 'slang',
    name: 'unicode_filename',
    cmdline: 'slang -q --diag-json - 設計.sv',
    output: <String>[
      '[',
      '  {',
      '    "severity": "warning",',
      '    "message": "幅切り捨て",',
      '    "optionName": "width-trunc",',
      '    "location": "設計.sv:3:1",',
      '    "symbolPath": "設計"',
      '  }',
      ']',
    ],
  ),
  _Case(
    engineId: 'slang',
    name: 'unrecognized_line',
    cmdline: 'slang --diag-json - top.sv',
    output: <String>[
      // Without `-q` slang wraps the array in its banner; the prose must
      // surface as notifications while the diagnostics still parse.
      'Top level design units:',
      '    top',
      '',
      '[',
      '  {',
      '    "severity": "warning",',
      '    "message": "unused variable \'spare\'",',
      '    "optionName": "unused-variable",',
      '    "location": "top.sv:6:1",',
      '    "symbolPath": "top.spare"',
      '  }',
      ']',
      'Build succeeded: 0 errors, 1 warning',
    ],
  ),
  _Case(
    engineId: 'slang',
    name: 'upstream_text_mode',
    cmdline: 'slang -q top.sv  # textModeFallback / slang < 8.0',
    output: <String>[
      "top.sv:15:23: error: use of undeclared identifier 'undeclared_thing'",
      '  assign narrow_out = undeclared_thing;',
      '                      ^~~~~~~~~~~~~~~~',
      "top.sv:8:15: warning: unused variable 'never_used' "
          '[-Wunused-variable]',
      '  logic       never_used;',
      '              ^',
    ],
  ),

  // ── Svlint (default rustc-style block report) ────────────────────────
  //
  // Svlint has no JSON mode. These cases used to assert a
  // `--output-format=json` one-object-per-line shape that no svlint release
  // emits (the flag makes svlint exit 2 without linting), so the engine
  // reported every run clean. The block below is what `svlint` prints by
  // default and is the only output that carries the rule name;
  // `captured/svlint_0_9_5_default/` holds the unedited real transcript.
  _Case(
    engineId: 'svlint',
    name: 'basic',
    cmdline: 'svlint top.sv',
    output: <String>[
      'Fail: non_blocking_assignment_in_always_comb',
      '   --> top.sv:15:5',
      '   |',
      '15 |     d <= ~q;',
      '   |     ^^^^^^^ hint  : Remove non-blocking assignment in '
          '`always_comb`.',
      '   |             reason: Scheduling between blocking and non-blocking '
          'assignments is non-deterministic.',
      '',
    ],
  ),
  _Case(
    engineId: 'svlint',
    name: 'path_with_spaces',
    cmdline: 'svlint "a dir/x.sv"',
    output: <String>[
      'Fail: tab_character',
      '   --> a dir/x.sv:3:1',
      '  |',
      '3 | \tlogic q;',
      '  | ^ hint  : Replace tab with spaces.',
      '  |   reason: Tabs may cause misalignment.',
      '',
    ],
  ),
  _Case(
    engineId: 'svlint',
    name: 'unicode_filename',
    cmdline: 'svlint 回路.sv',
    output: <String>[
      'Fail: keyword_forbidden_wire_reg',
      '   --> 回路.sv:2:1',
      '  |',
      '2 | wire クロック;',
      '  | ^^^^ hint  : 禁止',
      '  |      reason: Only SystemVerilog, not Verilog, has `logic`.',
      '',
    ],
  ),
  _Case(
    engineId: 'svlint',
    name: 'unrecognized_line',
    cmdline: 'svlint top.sv',
    output: <String>[
      // No `.svlint.toml` in reach: svlint says so once, then lints with
      // every rule on. The notice carries no finding and must surface as a
      // notification rather than be dropped.
      "Warning: Config file '.svlint.toml' is not found. Enable all rules",
      'Fail: keyword_forbidden_generate',
      '   --> top.sv:8:1',
      '  |',
      '8 | generate',
      '  | ^^^^^^^^ hint  : Remove `generate`/`endgenerate` keywords.',
      '  |          reason: Keywords `generate`/`endgenerate` do not change '
          'semantics of generate blocks.',
      '',
    ],
  ),
  _Case(
    engineId: 'svlint',
    name: 'parse_error',
    cmdline: 'svlint broken.sv',
    output: <String>[
      // A file svlint cannot parse was not linted. The error points at a
      // position, so it is an error-level finding on that file rather than
      // a silent clean result.
      'Error: parse error',
      '   --> broken.sv:5:10',
      '  |',
      '5 |     q <= ;',
      '  |          ^',
    ],
  ),

  // ── Yosys (check -assert stderr, parsed by crux_yosys) ───────────────
  _Case(
    engineId: 'yosys',
    name: 'check_assert',
    cmdline:
        'yosys -q -p "read_verilog cpu.sv; hierarchy -top cpu; '
        'check -assert"',
    output: <String>[
      '/proj/cpu.sv:42:5: Warning: synthesis: unused signal foo',
      '/proj/cpu.sv:7: ERROR: multiply driven net conflict',
    ],
  ),
  _Case(
    engineId: 'yosys',
    name: 'module_fallback',
    cmdline: 'yosys -q -p "check -assert"',
    output: <String>[
      r'Warning: Found multiply driven net \q in module \regfile',
    ],
  ),
  // Captured, not typed: the stderr of the real Yosys 0.70+post (Homebrew,
  // macOS arm64) running the cmdline below from inside the case directory,
  // so the recorded paths are the bare file name; exit status 1. The script
  // is the shape LintCrux's Yosys check builds (the `write_json` target was
  // discarded). The logic loop's cells and the latch's process name carry
  // their locations away from the warning line itself; the expected lines
  // are read off the RTL in yosys_check_engine_test.dart.
  _Case(
    engineId: 'yosys',
    name: 'loop_and_latch',
    cmdline:
        'yosys -q -p \'read_verilog "loop_and_latch.v"; '
        'hierarchy -check -top loop_and_latch; proc; check -assert; '
        'write_json "loop_and_latch.json"\'',
    output: <String>[
      r"Warning: Latch inferred for signal `\loop_and_latch.\q' from process "
          r"`\loop_and_latch.$proc$loop_and_latch.v:15$3': "
          r'$auto$proc_dlatch.cc:559:proc_dlatch$17',
      'Warning: found logic loop in module loop_and_latch:',
      r'    cell $or$loop_and_latch.v:13$2 ($or) source: '
          'loop_and_latch.v:13.15-13.21',
      '      B[0] --> Y[0]',
      r'    cell $and$loop_and_latch.v:12$1 ($and) source: '
          'loop_and_latch.v:12.15-12.21',
      '      B[0] --> Y[0]',
      "ERROR: Found 1 problems in 'check -assert'.",
    ],
    rtlFile: 'loop_and_latch.v',
    rtl: <String>[
      '// One combinational loop and one latch, for the Yosys check corpus.',
      'module loop_and_latch (',
      '  input  wire a,',
      '  input  wire b,',
      '  input  wire en,',
      '  input  wire d,',
      '  output wire y,',
      '  output reg  q',
      ');',
      '  wire n1;',
      '  wire n2;',
      '  assign n1 = a & n2;',
      '  assign n2 = b | n1;',
      '  assign y = n2;',
      '  always @* begin',
      '    if (en) q = d;',
      '  end',
      'endmodule',
    ],
  ),
  // The same RTL (`../loop_and_latch/loop_and_latch.v`) under the script the
  // Yosys check builds now, with `logger -warn "Latch inferred"` before
  // `proc` so a latch is a warning on every Yosys (lintcrux#81). Captured,
  // not typed, as `loop_and_latch` above, with the same Yosys 0.70+post:
  // 0.70 already warns, so the logger repeats the latch warning under its
  // `Found log message matching -W regex:` header. The golden has one latch.
  _Case(
    engineId: 'yosys',
    name: 'loop_and_latch_logger',
    cmdline:
        'yosys -q -p \'read_verilog "loop_and_latch.v"; '
        'hierarchy -check -top loop_and_latch; '
        'logger -warn "Latch inferred"; proc; check -assert; '
        'write_json "loop_and_latch.json"\'',
    output: <String>[
      r"Warning: Latch inferred for signal `\loop_and_latch.\q' from process "
          r"`\loop_and_latch.$proc$loop_and_latch.v:15$3': "
          r'$auto$proc_dlatch.cc:559:proc_dlatch$17',
      'Warning: Found log message matching -W regex:',
      r"Warning: Latch inferred for signal `\loop_and_latch.\q' from process "
          r"`\loop_and_latch.$proc$loop_and_latch.v:15$3': "
          r'$auto$proc_dlatch.cc:559:proc_dlatch$17',
      'Warning: found logic loop in module loop_and_latch:',
      r'    cell $or$loop_and_latch.v:13$2 ($or) source: '
          'loop_and_latch.v:13.15-13.21',
      '      B[0] --> Y[0]',
      r'    cell $and$loop_and_latch.v:12$1 ($and) source: '
          'loop_and_latch.v:12.15-12.21',
      '      B[0] --> Y[0]',
      "ERROR: Found 1 problems in 'check -assert'.",
    ],
  ),
  // Typed, not captured: no Yosys 0.52 was at hand. The latch lines Yosys
  // 0.52 (Ubuntu's package, the Linux CI runner's) prints for the same RTL
  // under the same script, from the transcript in lintcrux#81: 0.52 logs the
  // inference as plain text, which `-q` hides, so the logger's warning is the
  // only latch output and its second line has no `Warning: ` prefix. Process
  // and cell names as 0.70 gives them, with 0.52's `proc_dlatch.cc:432`.
  // `check` still reports the loop as a warning on 0.52 (lintcrux#81), so
  // the logger's lines are followed by the loop and the check summary
  // exactly as in the captured `loop_and_latch` (exit status 1 there too):
  // `proc` runs before `check`.
  _Case(
    engineId: 'yosys',
    name: 'loop_and_latch_logger_0_52',
    cmdline:
        'yosys -q -p \'read_verilog "loop_and_latch.v"; '
        'hierarchy -check -top loop_and_latch; '
        'logger -warn "Latch inferred"; proc; check -assert; '
        'write_json "loop_and_latch.json"\'',
    output: <String>[
      'Warning: Found log message matching -W regex:',
      r"Latch inferred for signal `\loop_and_latch.\q' from process "
          r"`\loop_and_latch.$proc$loop_and_latch.v:15$3': "
          r'$auto$proc_dlatch.cc:432:proc_dlatch$17',
      'Warning: found logic loop in module loop_and_latch:',
      r'    cell $or$loop_and_latch.v:13$2 ($or) source: '
          'loop_and_latch.v:13.15-13.21',
      '      B[0] --> Y[0]',
      r'    cell $and$loop_and_latch.v:12$1 ($and) source: '
          'loop_and_latch.v:12.15-12.21',
      '      B[0] --> Y[0]',
      "ERROR: Found 1 problems in 'check -assert'.",
    ],
  ),
];

void main() {
  const encoder = JsonEncoder.withIndent('  ');
  final roots = <String>[
    'test/fixtures/engines',
    'verification/fixtures/engines',
  ];
  var written = 0;
  for (final c in _cases) {
    final sarif = buildCorpusSarifMap(c.engineId, c.name, c.output);
    final goldenJson = '${encoder.convert(sarif)}\n';
    final outputText = '${c.output.join('\n')}\n';
    final cmdlineText = '${c.cmdline}\n';
    for (final root in roots) {
      final dir = Directory('$root/${c.engineId}/generated/${c.name}')
        ..createSync(recursive: true);
      File('${dir.path}/cmdline.txt').writeAsStringSync(cmdlineText);
      File('${dir.path}/output.txt').writeAsStringSync(outputText);
      File('${dir.path}/expected.sarif.json').writeAsStringSync(goldenJson);
      final rtlFile = c.rtlFile;
      if (rtlFile != null) {
        File('${dir.path}/$rtlFile').writeAsStringSync('${c.rtl.join('\n')}\n');
      }
    }
    written++;
  }
  stdout.writeln(
    'generate_engine_corpus: wrote $written cases × ${roots.length} trees '
    '(${written * roots.length * 3} files).',
  );
}
