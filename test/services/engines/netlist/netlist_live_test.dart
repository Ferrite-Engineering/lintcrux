// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertion for `netlist/initial-value`: the real netlist engine
// over a real Yosys with yosys-slang, on lintcrux#71's `plant` module
// (test/fixtures/systemverilog/netlist_initial_value/plant.sv), against the
// three findings the issue lists. Never against what this engine printed.
//
// Needs the OSS CAD Suite: set OSS_CAD_SUITE to the directory holding its
// bin/, or put a Yosys with yosys-slang on PATH. Tagged `oss-cad-live`,
// which the CI `Test` job excludes; NETLIST_LIVE_REQUIRED=1 turns a missing
// suite into a failure.

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/systemverilog/netlist_initial_value';

String? _suiteYosys() {
  final exe = Platform.isWindows ? 'yosys.exe' : 'yosys';
  final suite = Platform.environment['OSS_CAD_SUITE'];
  if (suite != null && suite.isNotEmpty) {
    final candidate = p.join(suite, 'bin', exe);
    return File(candidate).existsSync() ? candidate : null;
  }
  final pathVar = Platform.environment['PATH'] ?? '';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    final candidate = p.join(d, exe);
    if (File(candidate).existsSync()) return candidate;
  }
  return null;
}

void main() {
  late Directory scratch;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    scratch = Directory.systemTemp.createTempSync('netlist_live_');
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  test(
    'plant gives exactly q (line 2), cnt (line 3) and flag (line 4)',
    () async {
      final yosys = _suiteYosys();
      final hasSlang =
          yosys != null &&
          await YosysAvailabilityService(
            executableNameOverride: yosys,
          ).probeSlang();
      if (!hasSlang) {
        const reason =
            'no Yosys with yosys-slang; set OSS_CAD_SUITE or put the OSS CAD '
            'Suite on PATH';
        if (Platform.environment['NETLIST_LIVE_REQUIRED'] == '1') {
          fail('NETLIST_LIVE_REQUIRED=1 and $reason');
        }
        markTestSkipped(reason);
        return;
      }
      // The design and the ROM image its $readmemh loads, in the project
      // root, which is where Yosys runs.
      final root = p.join(scratch.path, 'project');
      Directory(root).createSync(recursive: true);
      final plant = File(
        p.join(_fixture, 'plant.sv'),
      ).copySync(p.join(root, 'plant.sv')).path;
      File(p.join(_fixture, 'rom.hex')).copySync(p.join(root, 'rom.hex'));

      final violations = await NetlistEngine()
          .run(
            LintRunRequest(
              sourceFiles: <String>[plant],
              sourceLanguages: <String, HdlLanguage>{
                plant: HdlLanguage.systemVerilog,
              },
              binary: EngineBinaryConfig(
                source: EngineBinarySource.custom,
                path: yosys,
              ),
              language: HdlLanguage.systemVerilog,
              topModule: 'plant',
              projectRoot: root,
              options: const <String, Object?>{
                'rules': <String>['initial-value'],
              },
            ),
          )
          .toList();

      final failures = violations.where((v) => v.isAnalysisFailure);
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      expect(
        {for (final v in violations) v.raw['signal']: v.location.line},
        <String, int>{'q': 2, 'cnt': 3, 'flag': 4},
      );
      for (final v in violations) {
        expect(v.ruleId, 'netlist/initial-value');
        expect(v.location.file, plant);
      }
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
