// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:path/path.dart' as p;

/// Gray-coded pointers and the per-bit-synchronized bus, in the open core.
///
/// Both run with the default [CdcDomainAnalysis] and the default [CdcEngine]:
/// no classifier is passed and no licence is read anywhere, so what these
/// assert is what every user of the open-core binary gets.
///
/// The expectations come from the design, not from what the tool printed:
///
/// - `gray_pointer_sync.v` is a textbook asynchronous-FIFO pointer crossing:
///   one gray-coded 4-bit register, one two-flop chain per bit. It is correct,
///   so it is a safe crossing and no rule fires.
/// - `per_bit_sync_bus.v` is the same structure on a binary 8-bit bus. It is
///   the classic wrong fix, so it is an error, `cdc/per-bit-sync-bus`.
/// - `grayscale_unsync.v` crosses an 8-bit bus whose name only contains the
///   letters `gray`, with no synchronizer. Recognition is a whole-token match,
///   so it is an unsynchronized bus, `cdc/unsync-multi-bit`.
const _fixtures = 'test/fixtures/verilog/cdc';

void main() {
  const analysis = CdcDomainAnalysis();
  late bool yosysAvailable;
  late Directory scratch;

  setUpAll(() async {
    final probe = await YosysAvailabilityService(
      runner: const DefaultProcessRunner(),
    ).probe();
    yosysAvailable = probe.isAvailable;
  });

  setUp(() => scratch = Directory.systemTemp.createTempSync('cdc_gray_'));
  tearDown(() => scratch.deleteSync(recursive: true));

  Future<NetlistModel> elaborate(String file, String top) async {
    final result = await YosysRunner().run(
      YosysRunRequest(
        sources: <YosysSourceFile>[YosysSourceFile('$_fixtures/$file')],
        topModule: top,
        // The engine's own pass list: `flatten` so cross-instance crossings
        // are visible, and not `opt`, which folds the structure being read.
        extraCommands: const <String>['flatten'],
      ),
    );
    if (result is! YosysRunSuccess) {
      fail(
        'elaboration of $file failed: '
        '${result is YosysRunFailure ? result.stderr : result}',
      );
    }
    return const YosysJsonParser().parse(result.rawJson);
  }

  /// The rules the real engine reports for [file], at error or warning.
  Future<Set<String>> engineFindings(String file, String top) async {
    final source = File(
      p.join(_fixtures, file),
    ).copySync(p.join(scratch.path, file)).path;
    final violations = await CdcEngine()
        .run(
          LintRunRequest(
            sourceFiles: <String>[source],
            sourceLanguages: <String, HdlLanguage>{source: HdlLanguage.verilog},
            binary: const EngineBinaryConfig.system(),
            language: HdlLanguage.verilog,
            topModule: top,
            projectRoot: scratch.path,
          ),
        )
        .toList();
    final failures = violations.where((v) => v.isAnalysisFailure).toList();
    expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
    return <String>{
      for (final v in violations)
        if (v.severity == Severity.error || v.severity == Severity.warning)
          v.ruleId,
    };
  }

  bool skipWithoutYosys() {
    if (yosysAvailable) return false;
    markTestSkipped('yosys not on PATH');
    return true;
  }

  group('a gray-coded pointer through a two-flop synchronizer', () {
    test("is one safe gray-coded crossing of the pointer's width", () async {
      if (skipWithoutYosys()) return;
      final result = analysis.analyze(
        await elaborate('gray_pointer_sync.v', 'gray_pointer_sync'),
      );
      expect(result.crossings, hasLength(1), reason: '${result.crossings}');
      final crossing = result.crossings.single;
      expect(crossing.width, 4);
      expect(crossing.netName, 'wptr_gray');
      expect(crossing.syncKind, CdcSyncKind.grayCoded);
      expect(crossing.isUnsafe, isFalse);
    });

    test('is neither unsync-multi-bit nor per-bit-sync-bus', () async {
      if (skipWithoutYosys()) return;
      final findings = await engineFindings(
        'gray_pointer_sync.v',
        'gray_pointer_sync',
      );
      expect(findings, isEmpty);
    });
  });

  group('a bus synchronized one bit at a time', () {
    test("is an unsafe per-bit crossing of the bus's width", () async {
      if (skipWithoutYosys()) return;
      final result = analysis.analyze(
        await elaborate('per_bit_sync_bus.v', 'per_bit_sync_bus'),
      );
      final bus = result.crossings.where((c) => c.width > 1).toList();
      expect(bus, hasLength(1), reason: '${result.crossings}');
      expect(bus.single.width, 8);
      expect(bus.single.syncKind, CdcSyncKind.perBitSyncBus);
      expect(
        bus.single.isUnsafe,
        isTrue,
        reason:
            'every bit is protected and the bus is not: it looks careful, '
            'silences every metastability warning and is more dangerous than '
            'leaving the bus alone',
      );
    });

    test('is reported as cdc/per-bit-sync-bus and nothing else', () async {
      if (skipWithoutYosys()) return;
      final findings = await engineFindings(
        'per_bit_sync_bus.v',
        'per_bit_sync_bus',
      );
      expect(findings, <String>{'cdc/per-bit-sync-bus'});
    });
  });

  group('a name that only contains "gray"', () {
    test('does not make an unsynchronized bus safe', () async {
      if (skipWithoutYosys()) return;
      final findings = await engineFindings(
        'grayscale_unsync.v',
        'grayscale_unsync',
      );
      expect(findings, <String>{'cdc/unsync-multi-bit'});
    });
  });

  group('a gray-coded pointer captured by one flop', () {
    test(
      'is still an unsynchronized bus: gray coding is not a synchronizer',
      () async {
        if (skipWithoutYosys()) return;
        final findings = await engineFindings(
          'gray_pointer_unsync.v',
          'gray_pointer_unsync',
        );
        expect(findings, <String>{'cdc/unsync-multi-bit'});
      },
    );
  });
}
