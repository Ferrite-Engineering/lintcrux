// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// ParseLimitation's decision and its per-engine table, on the recorded output
// of real engines (test/fixtures/cross_engine/svlint_parse_limitation; see
// its PROVENANCE.md). Every expected value is read off those transcripts or
// written by hand from the documented rules.

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/domain/models/waiver.dart';
import 'package:lintcrux/services/engines/verilator/verilator_parser.dart';
import 'package:lintcrux/services/violations/parse_limitation.dart';
import 'package:path/path.dart' as p;

import '../../support/svlint_parse_limitation_fixture.dart';

void main() {
  late Directory tmp;
  late String root;
  late Map<String, String> src;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_parse_limit_unit_');
    root = tmp.path;
    src = copyParseLimitationSources(root);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  EngineParseRecord record(
    String engineId,
    List<String> cases, {
    bool completed = true,
    List<String>? inputs,
  }) => EngineParseRecord(
    engineId: engineId,
    completed: completed,
    inputs:
        inputs ??
        <String>[for (final c in cases) src[kParseLimitationCases[c]]!],
    findings: <Violation>[
      for (final c in cases) ...recordedFindings(c, engineId, root),
    ],
  );

  List<Violation> svlint(String caseName) =>
      recordedFindings(caseName, 'svlint', root);

  group('the table: one entry per engine that parses SystemVerilog', () {
    test('lists exactly verilator, slang and verible', () {
      expect(
        ParseLimitation.parseErrorRules.keys.toSet(),
        <String>{'verilator', 'slang', 'verible'},
      );
    });

    test('verilator: a syntax error is one, warnings and coded errors are '
        'not; reach is the run', () {
      final rule = ParseLimitation.parseErrorRules['verilator']!;
      expect(rule.reach, ParseErrorReach.run);
      final syntax = recordedFindings('syntax_error', 'verilator', root);
      expect(syntax, hasLength(1));
      expect(rule.matches(syntax.single), isTrue);
      final warnings = recordedFindings('resetall_header', 'verilator', root);
      expect(warnings, hasLength(2));
      expect(warnings.where(rule.matches), isEmpty);
      // A coded error comes after the parse: Verilator's own shape.
      final coded = VerilatorParser(rootPath: root).parse(<String>[
        "%Error-PINNOTFOUND: ${src['t.sv']}:5:12: Pin not found: 'z'",
      ]);
      expect(coded.single.severity, Severity.error);
      expect(rule.matches(coded.single), isFalse);
    });

    test('slang: an error diagnostic is one, a clean build has none; reach '
        'is the run', () {
      final rule = ParseLimitation.parseErrorRules['slang']!;
      expect(rule.reach, ParseErrorReach.run);
      final syntax = recordedFindings('syntax_error', 'slang', root);
      expect(syntax.single.ruleId, 'slang/ExpectedExpression');
      expect(rule.matches(syntax.single), isTrue);
      expect(recordedFindings('inside_generate_if', 'slang', root), isEmpty);
      final warning = Violation(
        engineId: 'slang',
        ruleId: 'slang/unused-variable',
        severity: Severity.warning,
        message: "unused variable 'x'",
        location: SourceLocation(file: src['t.sv']!, line: 3, column: 9),
      );
      expect(rule.matches(warning), isFalse);
    });

    test('verible: "syntax error at token" is one, a lint rule is not; '
        'reach is the file', () {
      final rule = ParseLimitation.parseErrorRules['verible']!;
      expect(rule.reach, ParseErrorReach.file);
      final syntax = recordedFindings('syntax_error', 'verible', root);
      expect(syntax.single.ruleId, 'verible/UNCLASSIFIED');
      expect(rule.matches(syntax.single), isTrue);
      final style = recordedFindings('resetall_header', 'verible', root);
      expect(style, hasLength(2));
      expect(style.first.ruleId, 'verible/explicit-parameter-storage-type');
      expect(style.where(rule.matches), isEmpty);
    });
  });

  group('parsedFile', () {
    test('a completed engine with the file and no parse error parsed it', () {
      for (final id in <String>['verilator', 'slang', 'verible']) {
        expect(
          ParseLimitation.parsedFile(
            record(id, <String>['inside_generate_if']),
            src['t.sv']!,
          ),
          isTrue,
          reason: id,
        );
      }
    });

    test('an engine that rejected the file did not', () {
      for (final id in <String>['verilator', 'slang', 'verible']) {
        expect(
          ParseLimitation.parsedFile(
            record(id, <String>['syntax_error']),
            src['b.sv']!,
          ),
          isFalse,
          reason: id,
        );
      }
    });

    test('an engine that did not complete did not', () {
      expect(
        ParseLimitation.parsedFile(
          record('slang', <String>['inside_generate_if'], completed: false),
          src['t.sv']!,
        ),
        isFalse,
      );
    });

    test('an engine that was not given the file did not', () {
      expect(
        ParseLimitation.parsedFile(
          record(
            'slang',
            <String>['inside_generate_if'],
            inputs: <String>[src['m.sv']!],
          ),
          src['t.sv']!,
        ),
        isFalse,
      );
    });

    test('the file is matched however the input path is spelled', () {
      expect(
        ParseLimitation.parsedFile(
          record(
            'slang',
            <String>['inside_generate_if'],
            inputs: <String>[p.join(root, '.', 'sub', '..', 't.sv')],
          ),
          src['t.sv']!,
        ),
        isTrue,
      );
    });

    test('an engine outside the table never counts', () {
      for (final id in <String>['yosys', 'ghdl', 'cdc', 'svlint']) {
        expect(
          ParseLimitation.parsedFile(
            EngineParseRecord(
              engineId: id,
              completed: true,
              inputs: <String>[src['t.sv']!],
              findings: const <Violation>[],
            ),
            src['t.sv']!,
          ),
          isFalse,
          reason: id,
        );
      }
    });

    test('a whole-design engine with a syntax error in another file does not '
        'count for any file of its run', () {
      for (final id in <String>['verilator', 'slang']) {
        expect(
          ParseLimitation.parsedFile(
            record(id, <String>['inside_generate_if', 'syntax_error']),
            src['t.sv']!,
          ),
          isFalse,
          reason: id,
        );
      }
    });

    test('Verible, which reads each file alone, still counts for the clean '
        'file', () {
      expect(
        ParseLimitation.parsedFile(
          record('verible', <String>['inside_generate_if', 'syntax_error']),
          src['t.sv']!,
        ),
        isTrue,
      );
      expect(
        ParseLimitation.parsedFile(
          record('verible', <String>['inside_generate_if', 'syntax_error']),
          src['b.sv']!,
        ),
        isFalse,
      );
    });
  });

  group('rewrite', () {
    test('turns the parse error into a note naming the engines in order', () {
      final input = svlint('inside_generate_if');
      final out = ParseLimitation.rewrite(input, <EngineParseRecord>[
        record('verilator', <String>['inside_generate_if']),
        record('verible', <String>['inside_generate_if']),
        record('slang', <String>['inside_generate_if']),
      ]);
      final v = out.single;
      expect(v.engineId, 'svlint');
      expect(v.ruleId, 'svlint/parse-limitation');
      expect(v.severity, Severity.note);
      expect(
        v.message,
        'svlint could not parse this file, so svlint did not lint it; '
        'slang, verible and verilator parsed it without a syntax error',
      );
      expect(v.location, input.single.location);
      expect(v.raw['parsed_by'], <String>['slang', 'verible', 'verilator']);
      expect(v.raw['svlint.original'], <String, Object?>{
        'rule': 'svlint/parse_error',
        'message': 'parse error',
        'line': 2,
        'column': 27,
      });
      // svlint's own context lines are kept.
      expect(v.raw['svlint.context'], input.single.raw['svlint.context']);
    });

    test('two engines are joined with "and"', () {
      final out = ParseLimitation.rewrite(
        svlint('resetall_header'),
        <EngineParseRecord>[
          record('verilator', <String>['resetall_header']),
          record('slang', <String>['resetall_header']),
        ],
      );
      expect(
        out.single.message,
        'svlint could not parse this file, so svlint did not lint it; '
        'slang and verilator parsed it without a syntax error',
      );
    });

    test('returns its input, untouched, when no engine parsed the file', () {
      final input = svlint('syntax_error');
      final out = ParseLimitation.rewrite(input, <EngineParseRecord>[
        record('verilator', <String>['syntax_error']),
        record('slang', <String>['syntax_error']),
        record('verible', <String>['syntax_error']),
      ]);
      expect(identical(out, input), isTrue);
      expect(out.single.ruleId, 'svlint/parse_error');
      expect(out.single.severity, Severity.error);
    });

    test('returns its input with no other engine at all', () {
      final input = svlint('resetall_header');
      expect(
        identical(
          ParseLimitation.rewrite(input, const <EngineParseRecord>[]),
          input,
        ),
        isTrue,
      );
    });

    test('leaves svlint rule failures alone, as the same objects', () {
      final fail = Violation(
        engineId: 'svlint',
        ruleId: 'svlint/case_default',
        severity: Severity.warning,
        message: 'Use `default` in every `case` statement.',
        location: SourceLocation(file: src['m.sv']!, line: 1, column: 1),
      );
      final input = <Violation>[fail, ...svlint('resetall_header')];
      final out = ParseLimitation.rewrite(input, <EngineParseRecord>[
        record('slang', <String>['resetall_header']),
      ]);
      expect(out, hasLength(2));
      expect(identical(out.first, fail), isTrue);
      expect(out.last.ruleId, 'svlint/parse-limitation');
    });

    test('keeps a suppression the finding already had', () {
      final waived = svlint('inside_generate_if').single.copyWith(
        suppression: Waiver(
          id: 'w-1',
          ruleId: 'svlint/parse_error',
          filePath: src['t.sv']!,
          reason: 'known sv-parser gap',
          author: 'reviewer',
          createdAt: DateTime.utc(2026, 12, 29),
        ),
      );
      final out = ParseLimitation.rewrite(
        <Violation>[waived],
        <EngineParseRecord>[
          record('slang', <String>['inside_generate_if']),
        ],
      );
      expect(out.single.isSuppressed, isTrue);
    });
  });
}
