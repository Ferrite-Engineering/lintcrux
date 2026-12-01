// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertion for the synchronizer-shape fixtures
// (test/fixtures/verilog/cdc/cdc_holes.sv and cdc_sync_negatives.sv): the
// real CDC engine over a real Yosys, against the answer the RTL gives (the
// table in that directory's PROVENANCE.md). Never against what this engine
// printed.
//
// Gated as cdc_slang_live_test.dart is:
//
// - With yosys-slang (the OSS CAD Suite): set OSS_CAD_SUITE to the directory
//   holding its bin/, or put a Yosys with yosys-slang on PATH. Tagged
//   `oss-cad-live`, which the CI `Test` job excludes; CDC_LIVE_REQUIRED=1
//   turns a missing suite into a failure.
// - The Yosys on PATH, whichever frontend it reads SystemVerilog with: not
//   tagged, so the Linux CI leg (Ubuntu's Yosys) runs it on every push.

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/verilog/cdc';

bool get _required => Platform.environment['CDC_LIVE_REQUIRED'] == '1';

String? _onPath(String exe) {
  final pathVar = Platform.environment['PATH'] ?? '';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    final candidate = p.join(d, exe);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

String get _exe => Platform.isWindows ? 'yosys.exe' : 'yosys';

/// The suite's Yosys: OSS_CAD_SUITE/bin/yosys, else the `yosys` on PATH.
String? _suiteYosys() {
  final suite = Platform.environment['OSS_CAD_SUITE'];
  if (suite != null && suite.isNotEmpty) {
    final candidate = p.join(suite, 'bin', _exe);
    return File(candidate).existsSync() ? candidate : null;
  }
  return _onPath(_exe);
}

/// Runs the CDC engine over a copy of [name] (top module [top]) in [root].
Future<(String, List<Violation>)> _run(
  String yosys,
  String root,
  String name,
  String top,
) async {
  Directory(root).createSync(recursive: true);
  final source = File(
    p.join(_fixture, name),
  ).copySync(p.join(root, name)).path;
  final violations = await CdcEngine()
      .run(
        LintRunRequest(
          sourceFiles: <String>[source],
          sourceLanguages: <String, HdlLanguage>{
            source: HdlLanguage.systemVerilog,
          },
          binary: EngineBinaryConfig(
            source: EngineBinarySource.custom,
            path: yosys,
          ),
          language: HdlLanguage.systemVerilog,
          topModule: top,
          projectRoot: root,
        ),
      )
      .toList();
  return (source, violations);
}

/// The findings of one run, as rule and line, after checking that the run
/// completed.
Set<(String, int)> _findings(String source, List<Violation> violations) {
  final failures = violations.where((v) => v.isAnalysisFailure).toList();
  expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
  final findings = violations.where(
    (v) => v.severity == Severity.error || v.severity == Severity.warning,
  );
  for (final v in findings) {
    expect(v.location.file, source, reason: v.message);
  }
  return <(String, int)>{
    for (final v in findings) (v.ruleId, v.location.line),
  };
}

/// cdc_holes.sv: the four synchronizers (lines 14, 18, 24, 28) are silent;
/// `r4` (line 33, behind an enable and a reset) and `r5` (line 38, behind an
/// enable) are single-bit crossings. Nothing is a bus.
void _expectHoles(String source, List<Violation> violations) {
  expect(_findings(source, violations), <(String, int)>{
    ('cdc/unsync-single-bit', 33),
    ('cdc/unsync-single-bit', 38),
  });
  final summary = violations.singleWhere((v) => v.ruleId == 'cdc/summary');
  expect(summary.raw['unsafe'], 2, reason: summary.message);
}

/// cdc_sync_negatives.sv: every crossing stays reported, one bit each.
void _expectNegatives(String source, List<Violation> violations) {
  expect(_findings(source, violations), <(String, int)>{
    ('cdc/unsync-single-bit', 18),
    ('cdc/unsync-single-bit', 25),
    ('cdc/unsync-single-bit', 29),
    ('cdc/unsync-single-bit', 34),
  });
}

void main() {
  late Directory scratch;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    scratch = Directory.systemTemp.createTempSync('cdc_sync_shapes_live_');
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  Future<String?> slangYosys() async {
    final yosys = _suiteYosys();
    if (yosys != null &&
        await YosysAvailabilityService(
          executableNameOverride: yosys,
        ).probeSlang()) {
      return yosys;
    }
    const reason =
        'no Yosys with yosys-slang; set OSS_CAD_SUITE or put the OSS CAD '
        'Suite on PATH';
    if (_required) fail('CDC_LIVE_REQUIRED=1 and $reason');
    markTestSkipped(reason);
    return null;
  }

  String? pathYosys() {
    final yosys = _onPath(_exe);
    if (yosys == null) markTestSkipped('yosys not on PATH');
    return yosys;
  }

  test(
    'the Yosys on PATH: the synchronizer shapes are silent and the two '
    'unsynchronized flops are reported',
    () async {
      final yosys = pathYosys();
      if (yosys == null) return;
      final (source, violations) = await _run(
        yosys,
        p.join(scratch.path, 'project'),
        'cdc_holes.sv',
        'cdc_holes',
      );
      _expectHoles(source, violations);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'the Yosys on PATH: a stage in use, or a crossing on a reset or an '
    'enable, is still reported',
    () async {
      final yosys = pathYosys();
      if (yosys == null) return;
      final (source, violations) = await _run(
        yosys,
        p.join(scratch.path, 'project'),
        'cdc_sync_negatives.sv',
        'cdc_sync_negatives',
      );
      _expectNegatives(source, violations);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'with yosys-slang: the synchronizer shapes are silent and the two '
    'unsynchronized flops are reported',
    () async {
      final yosys = await slangYosys();
      if (yosys == null) return;
      final (source, violations) = await _run(
        yosys,
        p.join(scratch.path, 'project'),
        'cdc_holes.sv',
        'cdc_holes',
      );
      _expectHoles(source, violations);
      final summary = violations.singleWhere((v) => v.ruleId == 'cdc/summary');
      expect(summary.message, contains('read with yosys-slang'));
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'with yosys-slang: a stage in use, or a crossing on a reset or an '
    'enable, is still reported',
    () async {
      final yosys = await slangYosys();
      if (yosys == null) return;
      final (source, violations) = await _run(
        yosys,
        p.join(scratch.path, 'project'),
        'cdc_sync_negatives.sv',
        'cdc_sync_negatives',
      );
      _expectNegatives(source, violations);
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
