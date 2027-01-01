// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The live assertions for the netlist rules: the real netlist engine over a
// real Yosys with yosys-slang. `netlist/initial-value` on lintcrux#71's
// `plant` module (test/fixtures/systemverilog/netlist_initial_value/plant.sv),
// against the three findings the issue lists; `netlist/unreset-control` on
// the lintcrux#58 fixtures, against the registers the issue and the RTL
// name. Never against what this engine printed.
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

import 'unreset_control_expected.dart';

const _fixture = 'test/fixtures/systemverilog/netlist_initial_value';
const _strobeFixture = 'test/fixtures/systemverilog/netlist_strobe';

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

  // The second is a temp directory as under C:\Users\First Last\ on Windows:
  // `read_slang -f` takes no quoted name, so the command file cannot go
  // there.
  for (final spaced in <bool>[false, true]) {
    test(
      'plant gives exactly q (line 2), cnt (line 3) and flag (line 4)'
      '${spaced ? ', with a space in the temp directory' : ''}',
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

        final temp = Directory(p.join(scratch.path, 'First Last'))
          ..createSync();

        final violations =
            await NetlistEngine(
                  tempDirectory: spaced ? temp : null,
                )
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
        expect(
          failures,
          isEmpty,
          reason: failures.map((v) => v.message).join(),
        );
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

  // `netlist/unreset-control` through real Yosys on every lintcrux#58
  // fixture, against the registers the issue and the RTL name
  // (unreset_control_expected.dart).
  for (final entry in expectedUnresetRegisters.entries) {
    test(
      'unreset-control on ${entry.key} reports exactly ${entry.value}',
      () async {
        final yosys = _suiteYosys();
        final hasSlang =
            yosys != null &&
            await YosysAvailabilityService(
              executableNameOverride: yosys,
            ).probeSlang();
        if (!hasSlang) {
          const reason =
              'no Yosys with yosys-slang; set OSS_CAD_SUITE or put the OSS '
              'CAD Suite on PATH';
          if (Platform.environment['NETLIST_LIVE_REQUIRED'] == '1') {
            fail('NETLIST_LIVE_REQUIRED=1 and $reason');
          }
          markTestSkipped(reason);
          return;
        }
        final root = p.join(scratch.path, 'project');
        Directory(root).createSync(recursive: true);
        final source = File(
          p.join(unresetControlFixture, '${entry.key}.sv'),
        ).copySync(p.join(root, '${entry.key}.sv')).path;

        final violations = await NetlistEngine()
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
                projectRoot: root,
                options: const <String, Object?>{
                  'rules': <String>['unreset-control'],
                },
              ),
            )
            .toList();

        final failures = violations.where((v) => v.isAnalysisFailure);
        expect(
          failures,
          isEmpty,
          reason: failures.map((v) => v.message).join(),
        );
        expect(
          <Object?>{for (final v in violations) v.raw['register']},
          entry.value,
        );
        for (final v in violations) {
          expect(v.ruleId, 'netlist/unreset-control');
          expect(v.location.file, source);
        }
      },
      tags: 'oss-cad-live',
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }

  // lintcrux#72 over the same real Yosys: the issue example in name mode
  // gives exactly tick_bad, at its compare on line 13; the structural
  // fixture at the default threshold gives exactly the two counter compares
  // on lines 34 and 41 (counter ticks over four and three registers); the
  // point-of-use fixture gives exactly the compare gated by an input on line
  // 40, never the blocks under `tick_ok & run`; the counter-tick fixture
  // gives exactly its three ticks over two registers (lines 30, 35, 40); the
  // state decode over five registers (line 20) is reported at the default
  // threshold (all from the RTL, see
  // test/fixtures/systemverilog/netlist_strobe/PROVENANCE.md).
  for (final c in <({String design, String top, String rule, List<int> lines})>[
    (design: 'strobe', top: 'strobe', rule: 'strobe-from-logic', lines: [13]),
    (
      design: 'fanout',
      top: 'fanout',
      rule: 'enable-from-logic',
      lines: [34, 41],
    ),
    (design: 'gate', top: 'gate', rule: 'enable-from-logic', lines: [40]),
    (
      design: 'tick',
      top: 'tick',
      rule: 'enable-from-logic',
      lines: [30, 35, 40],
    ),
    (design: 'decode', top: 'decode', rule: 'enable-from-logic', lines: [20]),
  ]) {
    test(
      '${c.design} gives exactly the netlist/${c.rule} findings on lines '
      '${c.lines.join(', ')}',
      () async {
        final yosys = _suiteYosys();
        final hasSlang =
            yosys != null &&
            await YosysAvailabilityService(
              executableNameOverride: yosys,
            ).probeSlang();
        if (!hasSlang) {
          const reason =
              'no Yosys with yosys-slang; set OSS_CAD_SUITE or put the OSS '
              'CAD Suite on PATH';
          if (Platform.environment['NETLIST_LIVE_REQUIRED'] == '1') {
            fail('NETLIST_LIVE_REQUIRED=1 and $reason');
          }
          markTestSkipped(reason);
          return;
        }
        final root = p.join(scratch.path, 'project');
        Directory(root).createSync(recursive: true);
        final source = File(
          p.join(_strobeFixture, '${c.design}.sv'),
        ).copySync(p.join(root, '${c.design}.sv')).path;

        final violations = await NetlistEngine()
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
                topModule: c.top,
                projectRoot: root,
                options: <String, Object?>{
                  'rules': <String>[c.rule],
                },
              ),
            )
            .toList();

        final failures = violations.where((v) => v.isAnalysisFailure);
        expect(
          failures,
          isEmpty,
          reason: failures.map((v) => v.message).join(),
        );
        expect(violations.map((v) => v.location.line), c.lines);
        for (final v in violations) {
          expect(v.ruleId, 'netlist/${c.rule}');
          expect(v.location.file, source);
        }
      },
      tags: 'oss-cad-live',
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}
