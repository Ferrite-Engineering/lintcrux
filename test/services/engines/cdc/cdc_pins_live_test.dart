// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertion for the per-pin, mixed-domain, logic before a
// synchronizer and reconvergence fixtures (test/fixtures/verilog/cdc/
// cdc_pins.sv and cdc_reconv_bus.sv): the real CDC engine over a real Yosys,
// against the answer the RTL gives (the table in that directory's
// PROVENANCE.md). Never against what this engine printed.
//
// Gated as cdc_sync_shapes_live_test.dart is:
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
  String top, {
  bool strict = false,
}) async {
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
          options: <String, Object?>{if (strict) 'strict': true},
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

/// cdc_pins.sv: p1, p2, p3, p9 unsynchronized; p4, p5 mixed-domain logic;
/// p6 logic before the synchronizer; p7 and p8 silent, p8 reported in strict
/// mode only.
const _pins = <(String, int)>{
  ('cdc/unsync-single-bit', 23),
  ('cdc/unsync-single-bit', 27),
  ('cdc/unsync-single-bit', 32),
  ('cdc/mixed-domain-logic', 37),
  ('cdc/mixed-domain-logic', 41),
  ('cdc/logic-before-sync', 45),
  ('cdc/unsync-single-bit', 57),
};

/// cdc_reconv_bus.sv: b1 a bus synchronized bit by bit, r1 reconvergence; the
/// Gray bus b2 and the second synchronizer d1 silent.
const _reconv = <(String, int)>{
  ('cdc/per-bit-sync-bus', 24),
  ('cdc/reconvergence', 35),
};

void main() {
  late Directory scratch;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    scratch = Directory.systemTemp.createTempSync('cdc_pins_live_');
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
      '$label: each pin case is reported under its own rule, and strict '
      'mode adds the unmarked synchronizer',
      () async {
        final yosys = await yosysFor();
        if (yosys == null) return;
        final (source, violations) = await _run(
          yosys,
          p.join(scratch.path, 'project'),
          'cdc_pins.sv',
          'cdc_pins',
        );
        expect(_findings(source, violations), _pins);
        final (strictSource, strict) = await _run(
          yosys,
          p.join(scratch.path, 'strict'),
          'cdc_pins.sv',
          'cdc_pins',
          strict: true,
        );
        expect(_findings(strictSource, strict), <(String, int)>{
          ..._pins,
          ('cdc/missing-async-reg', 53),
        });
      },
      tags: tags,
      timeout: const Timeout(Duration(minutes: 5)),
    );

    test(
      '$label: the reconvergence and the per-bit bus are reported, the Gray '
      'bus and the second synchronizer are not',
      () async {
        final yosys = await yosysFor();
        if (yosys == null) return;
        final (source, violations) = await _run(
          yosys,
          p.join(scratch.path, 'project'),
          'cdc_reconv_bus.sv',
          'cdc_reconv_bus',
        );
        expect(_findings(source, violations), _reconv);
      },
      tags: tags,
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
