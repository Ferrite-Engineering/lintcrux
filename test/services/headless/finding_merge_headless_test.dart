// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The cross-engine merge on the headless path, with two fake engines: the
// first-party `cdc` and an external engine, `checkrtl`, both reporting the
// crossing captured by `top.sync_q`, and `checkrtl` reporting one more
// finding of its own. Every count below is read off those three findings by
// hand: two findings after the merge, the `cdc` one kept and naming
// `checkrtl`.

import 'dart:convert';
import 'dart:io';

import 'package:crux_mcp/crux_mcp.dart' show McpProgram;
import 'package:crux_telemetry/crux_telemetry.dart' show TelemetryConsentState;
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_args.dart';
import 'package:lintcrux/core/cli/cli_exit_codes.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/interfaces/violation_transformer.dart';
import 'package:lintcrux/domain/models/baseline_violation.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_baseline.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/domain/models/waiver.dart';
import 'package:lintcrux/headless/lint_document.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/headless/headless_runner.dart';
import 'package:lintcrux/services/sarif/sarif_reader.dart';
import 'package:lintcrux/services/telemetry/headless_telemetry.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

const String _key = 'crossing/reg:top.sync_q';

class _Engine implements LintEngine {
  _Engine(this.id, this.findings);

  @override
  final String id;
  final List<Violation> Function() findings;

  @override
  String get displayName => id;

  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.systemVerilog, HdlLanguage.verilog},
  );

  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async => '1.0';

  @override
  Stream<Violation> run(LintRunRequest request) =>
      Stream<Violation>.fromIterable(findings());

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);

  @override
  void cancel() {}
}

/// Waives every finding of one engine, as a managed waiver or a pragma
/// would: the transformer chain runs per engine, before the merge.
class _WaiveEngine implements ViolationTransformer {
  _WaiveEngine(this.engineId);

  final String engineId;

  @override
  Violation transform(Violation v) => v.engineId != engineId
      ? v
      : v.copyWith(
          suppression: Waiver(
            id: 'w-1',
            ruleId: v.ruleId,
            filePath: v.location.file,
            reason: 'accepted',
            author: 'reviewer',
            createdAt: DateTime.utc(2026, 12, 29),
          ),
        );
}

void main() {
  late Directory tmp;
  late String projectPath;
  late String source;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_merge_');
    source = p.join(tmp.path, 'top.sv');
    File(source).writeAsStringSync('module top; endmodule\n');
    projectPath = p.join(tmp.path, 'design.lintcrux');
    File(projectPath).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': 'design',
        'rootPath': '.',
        'sourceFiles': <String>['top.sv'],
        'language': 'systemverilog',
      }),
    );
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Violation cdcFinding() => Violation(
    engineId: 'cdc',
    ruleId: 'cdc/CDC_UNSYNC',
    severity: Severity.warning,
    message: 'unsynchronized crossing into top.sync_q',
    location: SourceLocation(file: source, line: 12, column: 3),
    raw: const <String, dynamic>{'merge_key': _key, 'dst_register': 'sync_q'},
  );

  Violation checkrtlFinding() => Violation(
    engineId: 'checkrtl',
    ruleId: 'checkrtl/cdc',
    severity: Severity.warning,
    message: 'sync_q: unsynchronized crossing',
    location: SourceLocation(file: source, line: 4, column: 1),
    raw: const <String, dynamic>{'merge_key': _key},
  );

  Violation checkrtlOwn() => Violation(
    engineId: 'checkrtl',
    ruleId: 'checkrtl/noscan',
    severity: Severity.note,
    message: 'register not scanned',
    location: SourceLocation(file: source, line: 20, column: 1),
  );

  EngineRegistry registry() => EngineRegistry(<LintEngine>[
    _Engine('cdc', () => <Violation>[cdcFinding()]),
    _Engine('checkrtl', () => <Violation>[checkrtlFinding(), checkrtlOwn()]),
  ]);

  CliArgs args({
    List<String> engines = const <String>[],
    bool failOnNew = false,
    String? exportFormat,
    String? out,
  }) => CliArgs(
    paths: <String>[projectPath],
    engineIds: engines,
    failOnNewViolations: failOnNew,
    exportFormat: exportFormat,
    exportOutputPath: out,
  );

  test('a crossing both engines report is one finding naming both', () async {
    final r = await HeadlessRunner(registry: registry()).run(args());
    expect(r.exitCode, CliExitCode.clean);
    expect(r.violations, hasLength(2));
    final merged = r.violations.singleWhere((v) => v.engineId == 'cdc');
    expect(merged.ruleId, 'cdc/CDC_UNSYNC');
    expect(merged.raw['also_reported_by'], <String>['checkrtl']);
    expect(merged.raw['dst_register'], 'sync_q');
    expect(merged.relatedLocations, <SourceLocation>[
      SourceLocation(file: source, line: 4, column: 1),
    ]);
    expect(
      r.violations.singleWhere((v) => v.engineId == 'checkrtl').ruleId,
      'checkrtl/noscan',
    );
    // Each engine's own status still counts what that engine reported.
    expect(r.statuses['checkrtl']!.violationCount, 2);
  });

  test('counts, total and paging are over merged findings', () async {
    final r = await HeadlessRunner(registry: registry()).run(args());
    const program = McpProgram(name: 'lintcrux', version: '9.9.9');
    final whole = buildLintDocument(program: program, result: r).toJson();
    final body = whole['body']! as Map<String, Object?>;
    expect(body['total'], 2);
    expect(body['counts'], <String, Object?>{
      'fatal': 0,
      'error': 0,
      'warning': 1,
      'note': 1,
      'suppressed': 0,
    });
    final findings = (body['findings']! as List<Object?>)
        .cast<Map<String, Object?>>();
    final cdc = findings.singleWhere((f) => f['engineId'] == 'cdc');
    expect(
      (cdc['raw']! as Map<String, Object?>)['also_reported_by'],
      <Object?>['checkrtl'],
    );
    final page = buildLintDocument(
      program: program,
      result: r,
      limit: 1,
      offset: 1,
    ).toJson();
    final pageBody = page['body']! as Map<String, Object?>;
    expect(pageBody['total'], 2);
    expect(pageBody['returned'], 1);
    expect(pageBody['truncated'], false);
  });

  test('a waiver on the dropped finding suppresses the merged one', () async {
    final r = await HeadlessRunner(
      registry: registry(),
      extraTransformers: <ViolationTransformer>[_WaiveEngine('checkrtl')],
    ).run(args());
    final merged = r.violations.singleWhere((v) => v.engineId == 'cdc');
    expect(merged.isSuppressed, isTrue);
    expect(r.suppressedCount, 2);
    expect(r.reportableViolations, isEmpty);
  });

  test('a waiver on the kept finding suppresses the merged one', () async {
    final r = await HeadlessRunner(
      registry: registry(),
      extraTransformers: <ViolationTransformer>[_WaiveEngine('cdc')],
    ).run(args());
    expect(r.suppressedCount, 1);
    expect(r.reportableViolations.single.ruleId, 'checkrtl/noscan');
  });

  group('the baseline match does not depend on the second engine', () {
    void writeBaseline(List<Violation> frozen) {
      File(p.join(tmp.path, '.lintcrux-baseline.json')).writeAsStringSync(
        jsonEncode(
          LintBaseline(
            baselineId: 'b',
            createdAt: DateTime.utc(2026, 12, 29),
            projectPath: tmp.path,
            frozenViolations: <BaselineViolation>[
              for (final v in frozen)
                BaselineViolation.fromViolation(v, projectRoot: tmp.path),
            ],
          ).toJson(),
        ),
      );
    }

    test('set with cdc alone, run with both: nothing new', () async {
      final alone = await HeadlessRunner(
        registry: registry(),
      ).run(args(engines: <String>['cdc']));
      writeBaseline(<Violation>[...alone.violations, checkrtlOwn()]);
      final both = await HeadlessRunner(
        registry: registry(),
      ).run(args(failOnNew: true));
      expect(both.exitCode, CliExitCode.clean);
      expect(both.newViolations, isEmpty);
      expect(both.persistingViolations, hasLength(2));
    });

    test('set with both, run with cdc alone: nothing new', () async {
      final both = await HeadlessRunner(registry: registry()).run(args());
      writeBaseline(both.violations);
      final alone = await HeadlessRunner(
        registry: registry(),
      ).run(args(engines: <String>['cdc'], failOnNew: true));
      expect(alone.exitCode, CliExitCode.clean);
      expect(alone.newViolations, isEmpty);
      expect(alone.resolvedViolationCount, 1);
    });
  });

  test('SARIF: one result, the other engines in its properties, and it '
      'reads back the same', () async {
    final out = p.join(tmp.path, 'out.sarif');
    final r = await HeadlessRunner(
      registry: registry(),
    ).run(args(exportFormat: 'sarif', out: out));
    expect(r.exitCode, CliExitCode.clean);
    final doc =
        jsonDecode(File(out).readAsStringSync()) as Map<String, Object?>;
    final results = <Map<String, Object?>>[
      for (final run
          in (doc['runs']! as List<Object?>).cast<Map<String, Object?>>())
        for (final res
            in (run['results']! as List<Object?>).cast<Map<String, Object?>>())
          <String, Object?>{
            ...res,
            'tool':
                ((run['tool']! as Map<String, Object?>)['driver']!
                    as Map<String, Object?>)['name'],
          },
    ];
    expect(results, hasLength(2));
    final crossing = results.singleWhere((res) => res['tool'] == 'cdc');
    expect(crossing['ruleId'], 'CDC_UNSYNC');
    final props = crossing['properties']! as Map<String, Object?>;
    expect(props['also_reported_by'], <Object?>['checkrtl']);
    expect(props['merge_key'], _key);
    expect(crossing['relatedLocations'], hasLength(1));
    expect(
      results.where(
        (res) => res['ruleId'] == 'cdc' && res['tool'] == 'checkrtl',
      ),
      isEmpty,
    );

    final read = const SarifReader().read(File(out).readAsStringSync());
    final back = <Violation>[for (final run in read.runs) ...run.violations];
    expect(back, hasLength(2));
    final again = back.singleWhere((v) => v.engineId == 'cdc');
    expect(alsoReportedBy(again), <String>['checkrtl']);
    expect(MergeKey.of(again), _key);
    expect(again.relatedLocations.single.line, 4);
    // Merging what was read back changes nothing.
    expect(FindingMerge.merge(back), back);
  });

  test('no telemetry event carries a merge key', () async {
    final telemetry = HeadlessTelemetry(
      consent: TelemetryConsentState.enabled,
      installationId: '00000000-0000-4000-8000-000000000001',
      appVersion: '0.0.0',
      endpoint: Uri.parse('https://telemetry.invalid/v1/events'),
      environment: const <String, String>{},
    );
    await HeadlessRunner(
      registry: registry(),
      telemetry: telemetry,
    ).run(args());
    expect(telemetry.pending, isNotEmpty);
    for (final e in telemetry.pending) {
      final text = '${e.name} ${jsonEncode(e.properties)}';
      expect(text, isNot(contains('sync_q')));
      expect(text, isNot(contains('merge_key')));
      expect(text, isNot(contains('also_reported_by')));
    }
  });
}
