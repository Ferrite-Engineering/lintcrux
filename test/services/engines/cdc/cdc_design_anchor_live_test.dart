// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertion for the design-anchor fixture
// (test/fixtures/systemverilog/cdc_design_anchor/): the real CDC engine over
// the Yosys on PATH, against the answer the RTL gives (see the fixture's
// PROVENANCE.md). Not tagged: the Linux CI leg installs Yosys and runs it on
// every push; it is skipped where no Yosys is on PATH.

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/systemverilog/cdc_design_anchor';

String? _onPath(String exe) {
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
    scratch = Directory.systemTemp.createTempSync('cdc_design_anchor_live_');
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  test(
    'aaa.sv (module other) first, top2.sv the top: the notes cite top2.sv:1',
    () async {
      final yosys = _onPath(Platform.isWindows ? 'yosys.exe' : 'yosys');
      if (yosys == null) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final root = p.join(scratch.path, 'project');
      Directory(root).createSync(recursive: true);
      final aaa = File(
        p.join(_fixture, 'aaa.sv'),
      ).copySync(p.join(root, 'aaa.sv')).path;
      final top2 = File(
        p.join(_fixture, 'top2.sv'),
      ).copySync(p.join(root, 'top2.sv')).path;

      final violations = await CdcEngine()
          .run(
            LintRunRequest(
              sourceFiles: <String>[aaa, top2],
              sourceLanguages: <String, HdlLanguage>{
                aaa: HdlLanguage.systemVerilog,
                top2: HdlLanguage.systemVerilog,
              },
              binary: EngineBinaryConfig(
                source: EngineBinarySource.custom,
                path: yosys,
              ),
              language: HdlLanguage.systemVerilog,
              topModule: 'top2',
              projectRoot: root,
            ),
          )
          .toList();

      final failures = violations.where((v) => v.isAnalysisFailure).toList();
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      final summary = violations.singleWhere((v) => v.ruleId == 'cdc/summary');
      // `module top2` is on line 1 of top2.sv.
      expect(summary.location.file, top2);
      expect(summary.location.line, 1);
      for (final v in violations.where(
        (v) => v.ruleId == 'cdc/analysis-note',
      )) {
        expect(v.location.file, top2);
        expect(v.location.line, 1);
      }
      expect(violations.where((v) => v.location.file == aaa), isEmpty);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
