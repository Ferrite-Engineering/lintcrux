// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Mutation proof for the checkrtl engine's decisions (standing rule 8): the
// severity a finding gets, what a waived finding becomes, and whether a Yosys
// run is a complete answer.
//
// Each oracle states the right answer for a fixed set of inputs, derived by
// hand from the plugin's docs/rules.md (its severity table; "checkrtl
// returns to Yosys normally whether there are findings or not") and the
// engine's documented rules (a qualified crossing is a warning; a run is
// complete only with exit 0, the end-of-report line and a readable report).
// The inputs are the plugin's own recorded output. The real code keeps every
// oracle; each deliberately broken variant, run through the same function,
// must be rejected.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_report.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

String _fixture(String name) =>
    File(p.join('test', 'fixtures', 'checkrtl', name)).readAsStringSync();

// ── Severity ────────────────────────────────────────────────────────────────

typedef _Grade = Severity Function(CheckrtlFinding finding);

/// `(rule, kind, expected)` for every finding of the recorded opt-in run,
/// from rules.md's table and the qualified rule.
const List<(String, String, Severity)> _expectedSeverities =
    <(String, String, Severity)>[
      ('cdc', 'not_held', Severity.error),
      ('cdc', 'qualified', Severity.warning),
      ('cdc', 'logic', Severity.error),
      ('cdcdup', 'duplicate', Severity.warning),
      ('reconv', 'reconvergence', Severity.error),
      ('rstglitch', 'computed', Severity.error),
      ('rstsync', 'external', Severity.error),
      ('xctrl', 'unreset_control', Severity.warning),
    ];

/// Hand-made findings for the grades no recording holds.
final List<(CheckrtlFinding, Severity)> _synthetic =
    <(CheckrtlFinding, Severity)>[
      (
        const CheckrtlFinding(
          rule: 'dftscore',
          kind: 'score',
          text: 't',
          severity: 'info',
        ),
        Severity.note,
      ),
      (
        const CheckrtlFinding(rule: 'cdc', kind: 'logic', text: 't'),
        Severity.error,
      ),
      (
        const CheckrtlFinding(
          rule: 'cdc',
          kind: 'logic',
          text: 't',
          severity: 'error',
          waived: true,
        ),
        Severity.note,
      ),
    ];

List<String> _severityOracle(_Grade grade) {
  final problems = <String>[];
  final report = CheckrtlReport.parse(_fixture('clocks_mix_optin.json'));
  for (final (rule, kind, expected) in _expectedSeverities) {
    final f = report.findings.singleWhere(
      (f) => f.rule == rule && f.kind == kind,
    );
    final got = grade(f);
    if (got != expected) problems.add('$rule/$kind: $got, not $expected');
  }
  for (final (f, expected) in _synthetic) {
    final got = grade(f);
    if (got != expected) {
      problems.add('${f.rule}/${f.kind} (${f.severity}): $got, not $expected');
    }
  }
  return problems;
}

// ── Completion ──────────────────────────────────────────────────────────────

typedef _Classify =
    CheckrtlRunOutcome Function({
      required int exitCode,
      required String stderr,
      required String log,
      required String reportJson,
    });

enum _Want { complete, designError, optionError, toolFailure }

List<String> _completionOracle(_Classify classify) {
  final log = _fixture('cdc_two_flop.yosys-log.txt');
  final json = _fixture('cdc_two_flop.json');
  final cases = <(String, _Want, CheckrtlRunOutcome)>[
    (
      'recorded clean run',
      _Want.complete,
      classify(exitCode: 0, stderr: '', log: log, reportJson: json),
    ),
    (
      'exit 0, no end-of-report line',
      _Want.toolFailure,
      classify(
        exitCode: 0,
        stderr: '',
        log: log.replaceAll(CheckrtlEngine.endOfReportMarker, ''),
        reportJson: json,
      ),
    ),
    (
      'exit 0, no report',
      _Want.toolFailure,
      classify(exitCode: 0, stderr: '', log: log, reportJson: ''),
    ),
    (
      'recorded version guard',
      _Want.toolFailure,
      classify(
        exitCode: 1,
        stderr: _fixture('version_mismatch.stderr'),
        log: '',
        reportJson: '',
      ),
    ),
    (
      'recorded reader error',
      _Want.designError,
      classify(
        exitCode: 1,
        stderr: _fixture('syntax_error.stderr'),
        log: '',
        reportJson: '',
      ),
    ),
    (
      'recorded unknown rule',
      _Want.optionError,
      classify(
        exitCode: 1,
        stderr: _fixture('unknown_rule.stderr'),
        log: '',
        reportJson: '',
      ),
    ),
    (
      'recorded unknown option',
      _Want.optionError,
      classify(
        exitCode: 1,
        stderr: _fixture('unknown_option.stderr'),
        log: '',
        reportJson: '',
      ),
    ),
    (
      'exit 139 after a full report',
      _Want.toolFailure,
      classify(exitCode: 139, stderr: '', log: log, reportJson: json),
    ),
  ];
  final problems = <String>[];
  for (final (name, want, got) in cases) {
    final ok = switch (want) {
      _Want.complete => got is CheckrtlCompleted,
      _Want.designError => got is CheckrtlDesignError,
      _Want.optionError => got is CheckrtlOptionError,
      _Want.toolFailure => got is CheckrtlToolFailure,
    };
    if (!ok) problems.add('$name: ${got.runtimeType}, not $want');
  }
  final guard = cases[3].$3;
  if (guard is CheckrtlToolFailure &&
      !(guard.reason.contains('built for: ') &&
          guard.reason.contains('running: '))) {
    problems.add('the version guard failure lost a version line');
  }
  final unknownRule = cases[5].$3;
  if (unknownRule is CheckrtlOptionError &&
      unknownRule.message != "checkrtl: unknown rule 'nosuchrule'.") {
    problems.add('the unknown rule lost the plugin line');
  }
  return problems;
}

// ── Merge key of an unconstrained clock ────────────────────────────────────

typedef _Key = String? Function(CheckrtlFinding finding, String? top);

/// The recorded run over the i60 clock fixture with its SDC
/// (i60_clocks_sdc.json): clk_c, mii_clk and nclk are clocks of the design
/// the SDC does not declare, all in the top module `i60_clocks`; the ghost
/// clock's missing object and the fabric multiplexer are about no one clock
/// net the constraints engine keys.
List<String> _mergeKeyOracle(_Key keyOf) {
  final problems = <String>[];
  final report = CheckrtlReport.parse(_fixture('i60_clocks_sdc.json'));
  final want = <String, String?>{
    'unconstrained:clk_c': 'unconstrained/clock:clk_c',
    'unconstrained:mii_clk': 'unconstrained/clock:mii_clk',
    'unconstrained:nclk': 'unconstrained/clock:nclk',
    'no_object:': null,
    'clock_mux:sel': null,
  };
  for (final f in report.findings) {
    final id = '${f.kind}:${f.wire}';
    if (!want.containsKey(id)) {
      problems.add('unexpected finding $id');
      continue;
    }
    final got = keyOf(f, 'i60_clocks');
    if (got != want[id]) problems.add('$id: $got, not ${want[id]}');
    // Under another top the nets are not top-level nets: no key.
    final other = keyOf(f, 'wrapper');
    if (other != null && f.rule == 'sdc') {
      problems.add('$id under another top: $other, not null');
    }
  }
  // A crossing keeps its own key.
  final crossing = CheckrtlReport.parse(
    _fixture('cdc_two_flop.json'),
  ).findings.singleWhere((f) => f.rule == 'cdc');
  if (keyOf(crossing, 'cdc_two_flop') != 'crossing/reg:cdc_two_flop.q') {
    problems.add('the crossing lost its key');
  }
  return problems;
}

// ── A waived finding ────────────────────────────────────────────────────────

typedef _ToViolation = Violation Function(CheckrtlFinding finding);

/// `(finding, rule id, severity, keyed, reason in the message)`: a waived
/// crossing is the CDC engine's reviewed-crossing note (rule
/// `<engine>/reviewed-crossing`, a note, the reason said, no merge key); a
/// waived finding of another rule is a note under its own rule, unkeyed; an
/// unwaived crossing is an error with its key. From the plugin's
/// docs/inputs.md ("Waivers": a waived finding is marked `"waived": true`
/// with its reason) and the CDC engine's documented reviewed crossing.
final List<(CheckrtlFinding, String, Severity, bool, String?)> _waivedCases =
    <(CheckrtlFinding, String, Severity, bool, String?)>[
      (
        const CheckrtlFinding(
          rule: 'cdc',
          kind: 'single_flop',
          text: 'register captures a_q with no synchronizer',
          severity: 'error',
          module: 'top',
          wire: 'q',
          waived: true,
          waiver: 'FIFO data: the word is stable',
        ),
        'checkrtl/reviewed-crossing',
        Severity.note,
        false,
        'FIFO data: the word is stable',
      ),
      (
        const CheckrtlFinding(
          rule: 'cdcbus',
          kind: 'bit_by_bit',
          text: 'bus synchronized bit by bit',
          severity: 'error',
          module: 'top',
          wire: 'b',
          waived: true,
          waiver: 'one-hot',
        ),
        'checkrtl/reviewed-crossing',
        Severity.note,
        false,
        'one-hot',
      ),
      (
        const CheckrtlFinding(
          rule: 'rstglitch',
          kind: 'computed',
          text: 'reset computed from two registers',
          severity: 'error',
          module: 'top',
          wire: 'held',
          waived: true,
          waiver: '(* checkrtl_waive *) on the signal',
        ),
        'checkrtl/rstglitch',
        Severity.note,
        false,
        '(* checkrtl_waive *) on the signal',
      ),
      (
        const CheckrtlFinding(
          rule: 'cdc',
          kind: 'single_flop',
          text: 'register captures a_q with no synchronizer',
          severity: 'error',
          module: 'top',
          wire: 'q',
        ),
        'checkrtl/cdc',
        Severity.error,
        true,
        null,
      ),
    ];

List<String> _waivedOracle(_ToViolation map) {
  final problems = <String>[];
  for (final (f, rule, severity, keyed, reason) in _waivedCases) {
    final v = map(f);
    final name = '${f.rule}${f.waived ? ' waived' : ''}';
    if (v.ruleId != rule) problems.add('$name: rule ${v.ruleId}, not $rule');
    if (v.severity != severity) {
      problems.add('$name: ${v.severity}, not $severity');
    }
    final hasKey = v.raw.containsKey(MergeKey.rawKey);
    if (hasKey != keyed) problems.add('$name: keyed $hasKey, not $keyed');
    if (reason != null && !v.message.contains(reason)) {
      problems.add('$name: the message lost the reason');
    }
  }
  return problems;
}

Violation _map(
  CheckrtlFinding f, {
  bool Function(CheckrtlFinding)? reviewed,
  Severity Function(CheckrtlFinding)? severity,
  String? Function(CheckrtlFinding)? mergeKey,
}) => CheckrtlFindingMapper.toViolation(
  f,
  paths: YosysSpanPathResolver(
    const LintRunRequest(
      sourceFiles: <String>[],
      binary: EngineBinaryConfig.system(),
      language: HdlLanguage.verilog,
    ),
  ),
  fallback: const SourceLocation(file: '', line: 1, column: 1),
  reviewed: reviewed ?? CheckrtlFindingMapper.isReviewedCrossing,
  severity: severity ?? CheckrtlFindingMapper.severityOf,
  mergeKey: mergeKey,
);

void main() {
  group('merge key', () {
    test('the real key keeps the oracle', () {
      expect(
        _mergeKeyOracle(
          (f, top) => CheckrtlFindingMapper.mergeKeyOf(f, topModule: top),
        ),
        isEmpty,
      );
    });

    final mutants = <String, _Key>{
      'no unconstrained kind keyed': (f, top) =>
          CheckrtlFindingMapper.mergeKeyOf(
            f,
            topModule: top,
            unconstrained: '<none>',
          ),
      'the top module not asked': (f, top) =>
          CheckrtlFindingMapper.mergeKeyOf(f, topModule: f.module),
    };
    for (final MapEntry(key: name, value: mutant) in mutants.entries) {
      test('the oracle rejects: $name', () {
        expect(_mergeKeyOracle(mutant), isNotEmpty);
      });
    }
  });

  group('a waived finding', () {
    test('the real mapping keeps the oracle', () {
      expect(_waivedOracle(_map), isEmpty);
    });

    final mutants = <String, _ToViolation>{
      'a waived crossing keeps its own rule': (f) =>
          _map(f, reviewed: (_) => false),
      'every waived finding a reviewed crossing': (f) =>
          _map(f, reviewed: (f) => f.waived),
      'cdcbus not a crossing': (f) => _map(
        f,
        reviewed: (f) => CheckrtlFindingMapper.isReviewedCrossing(
          f,
          crossings: const <String>{'cdc'},
        ),
      ),
      'a waived finding graded as if it were not waived': (f) => _map(
        f,
        severity: (f) => f.kind == CheckrtlFindingMapper.qualifiedKind
            ? Severity.warning
            : CheckrtlFindingMapper.gradeOf(f.severity),
      ),
      'a waived finding keeps its merge key': (f) => _map(
        f,
        mergeKey: (f) => CheckrtlFindingMapper.mergeKeyOf(f, keyWaived: true),
      ),
    };
    for (final MapEntry(key: name, value: mutant) in mutants.entries) {
      test('the oracle rejects: $name', () {
        expect(_waivedOracle(mutant), isNotEmpty);
      });
    }
  });

  group('severity', () {
    test('the real grading keeps the oracle', () {
      expect(_severityOracle(CheckrtlFindingMapper.severityOf), isEmpty);
    });

    final mutants = <String, _Grade>{
      'qualified not special': (f) =>
          CheckrtlFindingMapper.severityOf(f, qualified: '<none>'),
      'every grade an error': (f) =>
          CheckrtlFindingMapper.severityOf(f, grade: (_) => Severity.error),
      'info read as a warning': (f) => CheckrtlFindingMapper.severityOf(
        f,
        grade: (s) =>
            s == 'info' ? Severity.warning : CheckrtlFindingMapper.gradeOf(s),
      ),
      'a missing grade read as a warning': (f) =>
          CheckrtlFindingMapper.severityOf(
            f,
            grade: (s) =>
                s == null ? Severity.warning : CheckrtlFindingMapper.gradeOf(s),
          ),
      'warnings read as errors': (f) => CheckrtlFindingMapper.severityOf(
        f,
        grade: (s) => s == 'info' ? Severity.note : Severity.error,
      ),
    };
    for (final MapEntry(key: name, value: mutant) in mutants.entries) {
      test('the oracle rejects: $name', () {
        expect(_severityOracle(mutant), isNotEmpty);
      });
    }
  });

  group('completion', () {
    test('the real rule keeps the oracle', () {
      expect(_completionOracle(CheckrtlEngine.classify), isEmpty);
    });

    final mutants = <String, _Classify>{
      'the end-of-report line not required':
          ({
            required exitCode,
            required stderr,
            required log,
            required reportJson,
          }) => CheckrtlEngine.classify(
            exitCode: exitCode,
            stderr: stderr,
            log: log,
            reportJson: reportJson,
            marker: '',
          ),
      'the version guard not recognised':
          ({
            required exitCode,
            required stderr,
            required log,
            required reportJson,
          }) => CheckrtlEngine.classify(
            exitCode: exitCode,
            stderr: stderr,
            log: log,
            reportJson: reportJson,
            guardPhrase: '<never printed>',
          ),
      'checkrtl refusing its arguments read as a design error':
          ({
            required exitCode,
            required stderr,
            required log,
            required reportJson,
          }) => CheckrtlEngine.classify(
            exitCode: exitCode,
            stderr: stderr,
            log: log,
            reportJson: reportJson,
            refusal: (_) => null,
          ),
      'the exit status ignored':
          ({
            required exitCode,
            required stderr,
            required log,
            required reportJson,
          }) => CheckrtlEngine.classify(
            exitCode: 0,
            stderr: stderr,
            log: log,
            reportJson: reportJson,
          ),
    };
    for (final MapEntry(key: name, value: mutant) in mutants.entries) {
      test('the oracle rejects: $name', () {
        expect(_completionOracle(mutant), isNotEmpty);
      });
    }
  });
}
