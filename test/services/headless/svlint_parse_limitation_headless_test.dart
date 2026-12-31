// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// An svlint parse error on a file another engine of the same run parsed is a
// note about svlint, on the headless path, with the recorded output of real
// engines (test/fixtures/cross_engine/svlint_parse_limitation). Every
// expected value below is read off those transcripts by hand: svlint 0.9.5
// rejects m.sv at 2:10 and t.sv at 2:27, which Verilator 5.052, slang 12.2
// and Verible parse without a syntax error; every engine rejects b.sv.

import 'dart:convert';
import 'dart:io';

import 'package:crux_mcp/crux_mcp.dart' show McpProgram;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_args.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/headless/lint_document.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/headless/headless_run_result.dart';
import 'package:lintcrux/services/headless/headless_runner.dart';
import 'package:path/path.dart' as p;

import '../../support/svlint_parse_limitation_fixture.dart';

void main() {
  late Directory tmp;
  late String root;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_parse_limit_');
    root = tmp.path;
    copyParseLimitationSources(root);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  String project(List<String> sources) {
    final path = p.join(root, 'design.lintcrux');
    File(path).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': 'design',
        'rootPath': '.',
        'sourceFiles': sources,
        'language': 'systemverilog',
      }),
    );
    return path;
  }

  /// Each engine replays the recorded output of [caseName].
  EngineRegistry recorded(
    String caseName, {
    Map<String, Object> failures = const <String, Object>{},
  }) => EngineRegistry(<LintEngine>[
    for (final id in kRecordedEngineIds)
      RecordedEngine(
        id,
        findings: (_) => recordedFindings(caseName, id, root),
        failure: failures[id],
      ),
  ]);

  Future<HeadlessRunResult> run(
    String caseName,
    List<String> engines, {
    Map<String, Object> failures = const <String, Object>{},
  }) => HeadlessRunner(registry: recorded(caseName, failures: failures)).run(
    CliArgs(
      paths: <String>[
        project(<String>[kParseLimitationCases[caseName]!]),
      ],
      engineIds: engines,
    ),
  );

  Violation svlintFinding(HeadlessRunResult r) =>
      r.violations.singleWhere((v) => v.engineId == 'svlint');

  group('another engine parsed the file', () {
    test(
      '`resetall then a two-parameter header is a note about svlint',
      () async {
        final r = await run('resetall_header', kRecordedEngineIds);
        final v = svlintFinding(r);
        expect(v.ruleId, 'svlint/parse-limitation');
        expect(v.severity, Severity.note);
        expect(
          v.message,
          'svlint could not parse this file, so svlint did not lint it; '
          'slang, verible and verilator parsed it without a syntax error',
        );
        expect(
          v.location,
          SourceLocation(file: p.join(root, 'm.sv'), line: 2, column: 10),
        );
        expect(v.raw['parsed_by'], <String>['slang', 'verible', 'verilator']);
        expect(v.raw['svlint.original'], <String, Object?>{
          'rule': 'svlint/parse_error',
          'message': 'parse error',
          'line': 2,
          'column': 10,
        });
        expect(
          r.violations.where((v) => v.severity == Severity.error),
          isEmpty,
        );
        // svlint finished; the finding says what it could not lint.
        expect(r.statuses['svlint']!.violationCount, 1);
      },
    );

    test(
      '`inside` in a generate-if condition is a note about svlint',
      () async {
        final r = await run('inside_generate_if', kRecordedEngineIds);
        final v = svlintFinding(r);
        expect(v.ruleId, 'svlint/parse-limitation');
        expect(v.severity, Severity.note);
        expect(v.location.line, 2);
        expect(v.location.column, 27);
        expect(v.raw['parsed_by'], <String>['slang', 'verible', 'verilator']);
      },
    );

    test('one engine is enough, and the message names only it', () async {
      final r = await run('inside_generate_if', <String>['svlint', 'slang']);
      final v = svlintFinding(r);
      expect(v.ruleId, 'svlint/parse-limitation');
      expect(
        v.message,
        'svlint could not parse this file, so svlint did not lint it; '
        'slang parsed it without a syntax error',
      );
    });

    test('the --json document counts it as a note', () async {
      final r = await run('inside_generate_if', kRecordedEngineIds);
      final doc = buildLintDocument(
        program: const McpProgram(name: 'lintcrux', version: '9.9.9'),
        result: r,
      ).toJson();
      final body = doc['body']! as Map<String, Object?>;
      final counts = body['counts']! as Map<String, Object?>;
      expect(counts['error'], 0);
      expect(counts['note'], 1);
      final runs = (body['engine_runs']! as List<Object?>)
          .cast<Map<String, Object?>>();
      expect(
        runs.singleWhere((e) => e['id'] == 'svlint')['phase'],
        'completed',
      );
    });
  });

  group('stays an error', () {
    test('when svlint is the only engine', () async {
      final r = await run('resetall_header', <String>['svlint']);
      final v = svlintFinding(r);
      expect(v.ruleId, 'svlint/parse_error');
      expect(v.severity, Severity.error);
      expect(v.message, 'parse error');
    });

    test('when every other engine also rejects the file', () async {
      final r = await run('syntax_error', kRecordedEngineIds);
      final v = svlintFinding(r);
      expect(v.ruleId, 'svlint/parse_error');
      expect(v.severity, Severity.error);
    });

    test('when the only other engine failed', () async {
      final r = await run(
        'inside_generate_if',
        <String>['svlint', 'verilator'],
        failures: <String, Object>{
          'verilator': const EngineRunFailedException(
            engineId: 'verilator',
            exitCode: 1,
            reason: '%Error: Cannot find file containing module',
          ),
        },
      );
      expect(svlintFinding(r).ruleId, 'svlint/parse_error');
      expect(svlintFinding(r).severity, Severity.error);
    });
  });
}
