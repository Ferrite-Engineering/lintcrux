// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Mutation proof for ParseLimitation's decision (standing rule 8): whether
// another engine parsed the file svlint could not, which maps an engine
// result to a severity.
//
// The oracle states, from the documented rules alone, which svlint parse
// errors of a fixed set of runs become notes and which engines each note
// names. The runs are the recorded output of real engines
// (test/fixtures/cross_engine/svlint_parse_limitation). The real decision
// keeps the oracle. Each deliberately broken variant (an engine that did not
// complete counted, the file-among-inputs test dropped, every reach treated
// as per file, parse errors ignored, engines outside the table counted, no
// engine ever counted, and each table entry's test broken in turn) runs
// through the same `ParseLimitation.rewrite`, and the oracle must reject
// every one.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/violations/parse_limitation.dart';

import '../../support/svlint_parse_limitation_fixture.dart';

typedef _Parsed = bool Function(EngineParseRecord record, String file);

void main() {
  late Directory tmp;
  late String root;
  late Map<String, String> src;

  setUpAll(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_parse_limit_mut_');
    root = tmp.path;
    src = copyParseLimitationSources(root);
  });

  tearDownAll(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  EngineParseRecord rec(
    String id,
    List<String> cases, {
    bool completed = true,
    List<String>? inputs,
  }) => EngineParseRecord(
    engineId: id,
    completed: completed,
    inputs:
        inputs ??
        <String>[for (final c in cases) src[kParseLimitationCases[c]]!],
    findings: <Violation>[
      for (final c in cases) ...recordedFindings(c, id, root),
    ],
  );

  /// One scenario: svlint's findings for [svlintCase], the other engines,
  /// and the engines the note must name (empty: it stays an error).
  final scenarios =
      <(String, String, List<EngineParseRecord> Function(), List<String>)>[];

  void scenario(
    String name,
    String svlintCase,
    List<EngineParseRecord> Function() others,
    List<String> expected,
  ) => scenarios.add((name, svlintCase, others, expected));

  scenario(
    'every engine parsed the resetall header',
    'resetall_header',
    () => <EngineParseRecord>[
      rec('verilator', <String>['resetall_header']),
      rec('slang', <String>['resetall_header']),
      rec('verible', <String>['resetall_header']),
    ],
    <String>['slang', 'verible', 'verilator'],
  );
  scenario(
    'verilator alone parsed `inside`',
    'inside_generate_if',
    () => <EngineParseRecord>[
      rec('verilator', <String>['inside_generate_if']),
    ],
    <String>['verilator'],
  );
  scenario(
    'slang alone parsed `inside`',
    'inside_generate_if',
    () => <EngineParseRecord>[
      rec('slang', <String>['inside_generate_if']),
    ],
    <String>['slang'],
  );
  scenario(
    'verible alone parsed `inside`',
    'inside_generate_if',
    () => <EngineParseRecord>[
      rec('verible', <String>['inside_generate_if']),
    ],
    <String>['verible'],
  );
  scenario(
    'every engine rejected the syntax error',
    'syntax_error',
    () => <EngineParseRecord>[
      rec('verilator', <String>['syntax_error']),
      rec('slang', <String>['syntax_error']),
      rec('verible', <String>['syntax_error']),
    ],
    <String>[],
  );
  scenario(
    'verilator alone rejected the syntax error',
    'syntax_error',
    () => <EngineParseRecord>[
      rec('verilator', <String>['syntax_error']),
    ],
    <String>[],
  );
  scenario(
    'slang alone rejected the syntax error',
    'syntax_error',
    () => <EngineParseRecord>[
      rec('slang', <String>['syntax_error']),
    ],
    <String>[],
  );
  scenario(
    'verible alone rejected the syntax error',
    'syntax_error',
    () => <EngineParseRecord>[
      rec('verible', <String>['syntax_error']),
    ],
    <String>[],
  );
  scenario(
    'the engine that would have counted failed',
    'inside_generate_if',
    () => <EngineParseRecord>[
      rec('slang', <String>['inside_generate_if'], completed: false),
    ],
    <String>[],
  );
  scenario(
    'the engine that would have counted was not given the file',
    'inside_generate_if',
    () => <EngineParseRecord>[
      rec(
        'slang',
        <String>['inside_generate_if'],
        inputs: <String>[src['m.sv']!],
      ),
    ],
    <String>[],
  );
  scenario(
    'a syntax error elsewhere in a whole-design run; Verible still counts',
    'inside_generate_if',
    () => <EngineParseRecord>[
      rec('verilator', <String>['inside_generate_if', 'syntax_error']),
      rec('slang', <String>['inside_generate_if', 'syntax_error']),
      rec('verible', <String>['inside_generate_if', 'syntax_error']),
    ],
    <String>['verible'],
  );
  scenario(
    'an engine outside the table, clean, with the file',
    'inside_generate_if',
    () => <EngineParseRecord>[
      EngineParseRecord(
        engineId: 'yosys',
        completed: true,
        inputs: <String>[src['t.sv']!],
        findings: const <Violation>[],
      ),
    ],
    <String>[],
  );

  /// The scenarios [parsed] gets wrong, by name.
  List<String> oracleFailures(_Parsed parsed) {
    final failures = <String>[];
    for (final (name, svlintCase, others, expected) in scenarios) {
      final out = ParseLimitation.rewrite(
        recordedFindings(svlintCase, 'svlint', root),
        others(),
        parsed: parsed,
      );
      final v = out.single;
      final ok = expected.isEmpty
          ? v.ruleId == 'svlint/parse_error'
          : v.ruleId == 'svlint/parse-limitation' &&
                (v.raw['parsed_by'] as List).join(',') == expected.join(',');
      if (!ok) failures.add(name);
    }
    return failures;
  }

  /// The real decision with [rules] in place of the table.
  _Parsed withRules(Map<String, EngineParseErrorRule> rules) =>
      (record, file) => ParseLimitation.parsedFile(record, file, rules: rules);

  /// The table with [engineId]'s test replaced by [matches].
  Map<String, EngineParseErrorRule> tableWith(
    String engineId,
    bool Function(Violation) matches,
  ) => <String, EngineParseErrorRule>{
    ...ParseLimitation.parseErrorRules,
    engineId: EngineParseErrorRule(
      reach: ParseLimitation.parseErrorRules[engineId]!.reach,
      matches: matches,
    ),
  };

  test('the real decision keeps the oracle', () {
    expect(oracleFailures(ParseLimitation.parsedFile), isEmpty);
  });

  final mutants = <String, _Parsed>{
    'an engine that did not complete counts': (record, file) =>
        ParseLimitation.parsedFile(
          EngineParseRecord(
            engineId: record.engineId,
            completed: true,
            inputs: record.inputs,
            findings: record.findings,
          ),
          file,
        ),
    'the file need not be among the inputs': (record, file) =>
        ParseLimitation.parsedFile(
          EngineParseRecord(
            engineId: record.engineId,
            completed: record.completed,
            inputs: <String>[...record.inputs, file],
            findings: record.findings,
          ),
          file,
        ),
    'every reach is per file': withRules(<String, EngineParseErrorRule>{
      for (final e in ParseLimitation.parseErrorRules.entries)
        e.key: EngineParseErrorRule(
          reach: ParseErrorReach.file,
          matches: e.value.matches,
        ),
    }),
    'parse errors are ignored': withRules(<String, EngineParseErrorRule>{
      for (final e in ParseLimitation.parseErrorRules.entries)
        e.key: EngineParseErrorRule(
          reach: e.value.reach,
          matches: (_) => false,
        ),
    }),
    'any engine counts': (record, file) =>
        record.completed &&
        record.inputs.contains(file) &&
        ParseLimitation.parsedFile(
          EngineParseRecord(
            engineId:
                ParseLimitation.parseErrorRules.containsKey(record.engineId)
                ? record.engineId
                : 'verible',
            completed: record.completed,
            inputs: record.inputs,
            findings: record.findings,
          ),
          file,
        ),
    'no engine ever counts': (_, _) => false,
    'verilator never reports a parse error': withRules(
      tableWith('verilator', (_) => false),
    ),
    'slang never reports a parse error': withRules(
      tableWith('slang', (_) => false),
    ),
    'verible never reports a parse error': withRules(
      tableWith('verible', (_) => false),
    ),
  };

  for (final entry in mutants.entries) {
    test('the oracle rejects: ${entry.key}', () {
      expect(oracleFailures(entry.value), isNotEmpty);
    });
  }
}
