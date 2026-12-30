// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Mutation proof for the checkrtl engine's two decisions (standing rule 8):
// the severity a finding gets, and whether a Yosys run is a complete answer.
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
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_report.dart';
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

void main() {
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
