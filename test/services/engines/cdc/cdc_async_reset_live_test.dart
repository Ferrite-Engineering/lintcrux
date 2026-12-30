// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertion for cdc/async-reset-from-logic: the real CDC engine over
// a real Yosys on arst_combo.sv and arst_extra.sv (test/fixtures/verilog/cdc/),
// against the answer the RTL gives (PROVENANCE.md), never against what this
// engine printed.
//
// Gated as cdc_pins_live_test.dart is:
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
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/verilog/cdc';
const _rule = 'cdc/async-reset-from-logic';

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

/// The CDC engine's errors and warnings over a copy of [name] in [root], as
/// rule and line, after checking that the run completed.
Future<Set<(String, int)>> _run(
  String yosys,
  String root,
  String name, {
  Map<String, int> testModePins = const <String, int>{},
}) async {
  Directory(root).createSync(recursive: true);
  final source = File(
    p.join(_fixture, '$name.sv'),
  ).copySync(p.join(root, '$name.sv')).path;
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
          topModule: name,
          projectRoot: root,
          testModePins: testModePins,
        ),
      )
      .toList();
  final failures = violations.where((v) => v.isAnalysisFailure).toList();
  expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
  final findings = violations.where(
    (v) => v.severity == Severity.error || v.severity == Severity.warning,
  );
  for (final v in findings) {
    expect(v.location.file, source, reason: v.message);
  }
  return <(String, int)>{for (final v in findings) (v.ruleId, v.location.line)};
}

void main() {
  late Directory scratch;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    scratch = Directory.systemTemp.createTempSync('cdc_arst_live_');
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

  for (final (label, tags) in <(String, String?)>[
    ('the Yosys on PATH', null),
    ('with yosys-slang', 'oss-cad-live'),
  ]) {
    Future<String?> yosysFor() async =>
        tags == null ? pathYosys() : await slangYosys();

    test(
      '$label: arst_combo reports cases 1 and 2, not case 0',
      () async {
        final yosys = await yosysFor();
        if (yosys == null) return;
        expect(
          await _run(yosys, p.join(scratch.path, 'combo'), 'arst_combo'),
          <(String, int)>{(_rule, 26), (_rule, 32)},
        );
      },
      tags: tags,
      timeout: const Timeout(Duration(minutes: 5)),
    );

    test(
      '$label: arst_extra reports cases 3 and 4, not case 5; case 3 is '
      'silent with test_mode held',
      () async {
        final yosys = await yosysFor();
        if (yosys == null) return;
        expect(
          await _run(yosys, p.join(scratch.path, 'extra'), 'arst_extra'),
          <(String, int)>{(_rule, 24), (_rule, 30)},
        );
        expect(
          await _run(
            yosys,
            p.join(scratch.path, 'held'),
            'arst_extra',
            testModePins: const <String, int>{'test_mode': 0},
          ),
          <(String, int)>{(_rule, 30)},
        );
      },
      tags: tags,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
