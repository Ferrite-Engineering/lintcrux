// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertion for `netlist/iob-flop` and `netlist/sync-in-srl`: the
// real netlist engine over a real Yosys, running `synth_xilinx`, on
// lintcrux#63's `iob_srl` module
// (test/fixtures/systemverilog/netlist_mapped/iob_srl.sv), against the
// issue's table, and on `srl_port` and `fd_prims` beside it, against their
// RTL (the fixture's PROVENANCE.md). Never against what this engine printed.
//
// Needs a Yosys: set OSS_CAD_SUITE to the directory holding its bin/, or
// put one on PATH. With or without yosys-slang (the engine reads with it
// when it is there, and gives it the Xilinx black boxes it needs for the
// primitives these designs instantiate without defining). Tagged `oss-cad-live`, which the CI `Test` job
// excludes; NETLIST_LIVE_REQUIRED=1 turns a missing Yosys into a failure.

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/systemverilog/netlist_mapped';

String? _yosys() {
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
    scratch = Directory.systemTemp.createTempSync('netlist_mapped_live_');
  });
  tearDown(() => scratch.deleteSync(recursive: true));

  /// The engine's findings for the fixture design [top] with both rules on,
  /// or `null` (test skipped) without a Yosys. [design] receives the path
  /// the design was copied to.
  Future<List<Violation>?> runOn(
    String top, {
    void Function(String design)? design,
  }) async {
    final yosys = _yosys();
    if (yosys == null) {
      const reason = 'no Yosys; set OSS_CAD_SUITE or put Yosys on PATH';
      if (Platform.environment['NETLIST_LIVE_REQUIRED'] == '1') {
        fail('NETLIST_LIVE_REQUIRED=1 and $reason');
      }
      markTestSkipped(reason);
      return null;
    }
    final root = p.join(scratch.path, 'project');
    Directory(root).createSync(recursive: true);
    final path = File(
      p.join(_fixture, '$top.sv'),
    ).copySync(p.join(root, '$top.sv')).path;
    design?.call(path);
    return await NetlistEngine()
        .run(
          LintRunRequest(
            sourceFiles: <String>[path],
            sourceLanguages: <String, HdlLanguage>{
              path: HdlLanguage.systemVerilog,
            },
            binary: EngineBinaryConfig(
              source: EngineBinarySource.custom,
              path: yosys,
            ),
            language: HdlLanguage.systemVerilog,
            topModule: top,
            projectRoot: root,
            options: const <String, Object?>{
              'rules': <String>['iob-flop', 'sync-in-srl'],
              'targetFamily': 'xilinx',
            },
          ),
        )
        .toList();
  }

  test(
    'iob_srl: din, dout, led (and y) are not I/O flops; synth_xilinx packs '
    's1..s3 into one SRL16E',
    () async {
      late String design;
      final violations = await runOn('iob_srl', design: (d) => design = d);
      if (violations == null) return;

      final failures = violations.where((v) => v.isAnalysisFailure);
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      expect(
        {
          for (final v in violations)
            if (v.ruleId == 'netlist/iob-flop') v.raw['port']: v.location.line,
        },
        <String, int>{'din': 5, 'dout': 6, 'led': 7, 'y': 10},
      );
      final srl = violations.singleWhere(
        (v) => v.ruleId == 'netlist/sync-in-srl',
      );
      expect(srl.raw['stages'], <String>['s1', 's2', 's3']);
      expect(srl.raw['cellType'], 'SRL16E');
      expect(srl.location.file, design);
      expect(srl.location.line, 21);
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'srl_port: the ASYNC_REG stages s1 and s2 with the output port as the '
    'third flop are one SRL16E, tied back by its input',
    () async {
      final violations = await runOn('srl_port');
      if (violations == null) return;
      final failures = violations.where((v) => v.isAnalysisFailure);
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      final srl = violations.singleWhere(
        (v) => v.ruleId == 'netlist/sync-in-srl',
      );
      expect(srl.raw['stages'], <String>['s1', 's2']);
      expect(srl.raw['cellType'], 'SRL16E');
      expect(srl.location.line, 7);
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'fd_prims: hand-instantiated FDRE and FDCE are flops; only din_en, '
    'dshared and nshared are findings',
    () async {
      final violations = await runOn('fd_prims');
      if (violations == null) return;
      final failures = violations.where((v) => v.isAnalysisFailure);
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      expect(
        {
          for (final v in violations)
            if (v.ruleId == 'netlist/iob-flop') v.raw['port']: v.location.line,
        },
        <String, int>{'din_en': 6, 'dshared': 8, 'nshared': 9},
      );
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'io_prims: IBUFDS, ODDR and STARTUPE2 stay cells of their own type, so '
    'no pin is a finding (the fixture PROVENANCE.md answer)',
    () async {
      final violations = await runOn('io_prims');
      if (violations == null) return;
      final failures = violations.where((v) => v.isAnalysisFailure);
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      expect(
        violations.where((v) => v.ruleId == 'netlist/iob-flop'),
        isEmpty,
      );
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'buf_prims: IBUF and OBUF (with an IOSTANDARD parameter) and BUFG, which '
    'Yosys ships only as whiteboxes, stay cells of their own type, so no pin '
    'is a finding',
    () async {
      final violations = await runOn('buf_prims');
      if (violations == null) return;
      final failures = violations.where((v) => v.isAnalysisFailure);
      expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
      expect(
        violations.where((v) => v.ruleId == 'netlist/iob-flop'),
        isEmpty,
      );
    },
    tags: 'oss-cad-live',
    timeout: const Timeout(Duration(minutes: 5)),
  );
}
