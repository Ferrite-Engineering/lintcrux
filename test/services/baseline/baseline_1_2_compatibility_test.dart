// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/baseline_violation.dart';
import 'package:lintcrux/domain/models/bookmarked_violation.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/lint_baseline.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/baseline/baseline_filter.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/headless/cli_baseline_reader.dart';
import 'package:path/path.dart' as p;

/// A baseline written by LintCrux 1.2 still matches after the CDC finding
/// messages lost their em dashes and took American spellings.
///
/// The fixture, `test/fixtures/baseline/lintcrux-1.2-cdc-baseline.json`, is a
/// version 2 baseline as 1.2 writes it, set in a checkout at `/srv/soc`.
/// Its messages are the 1.2 words, taken from `cdc_engine.dart` and
/// `cdc_domain_analysis.dart` at the v1.2.0 tag (the first two CDC findings
/// and their summaries are what 1.2's engine reports for the CDC fixtures in
/// this repository). Its fingerprints, and the [_newFingerprints] below, were
/// derived outside this code from the `crux-fnv1a64/1` definition: FNV-1a 64
/// over the UTF-16 code units of the rule id, the project-relative file and
/// the message with white space collapsed, joined by `|`.
///
/// The reader is the one the `--fail-on-new-violations` gate and the MCP
/// `lint` tool's `new_only` use ([CliBaselineReader], then
/// [BaselineFilter.classify]); the desktop's store parses the same file with
/// the same [LintBaseline.fromJson].
const _fixture = 'test/fixtures/baseline/lintcrux-1.2-cdc-baseline.json';

/// Fingerprints of the four reworded findings in their 2.0 words, by rule and
/// file, derived as the fixture's were.
const _newFingerprints = <String, String>{
  'cdc/unsync-multi-bit': '9d7b0923d6683493',
  'cdc/analysis-note': '5e7db6e040c0496a',
  'cdc/per-bit-sync-bus': 'c8e733fecc1420e8',
  'cdc/combo-in-sync': '8c61ba9337fe98d0',
};

/// The two CDC summaries, which 2.0 spells "analyzed" where 1.2 wrote
/// "analysed": their 2.0 words and fingerprints, derived as the fixture's
/// were (the derivation reproduces the stored 1.2 fingerprints
/// `8bf2d25a04c62daa` and `30c100c1925d4b8d` from the 1.2 words first).
const _respelledSummaries = <String, String>{
  'CDC analyzed 2 clock domain(s) (clk_a, clk_b) and found 2 crossing(s), '
          '1 unsafe.':
      '9db32e076c4cfebd',
  'CDC analyzed 1 clock domain(s) (clk) and found 0 crossing(s), 0 unsafe.':
      'af23e01afa8ceba4',
};

/// Entries whose messages 2.0 did not change, with their stored fingerprints:
/// the migration must leave every one of them exactly as stored.
const _unchanged = <String, String>{
  'u_bridge.shadow: register with no CLK connection': '35ae8e2db6ce248f',
  'Operator ASSIGNW expects 4 bits on the Assign RHS — but the RHS '
          'generates 8 bits.':
      'c6e66c69cd49ba8c',
};

/// The same findings as 2.0 reports them, in a different checkout.
const _root = '/work/ci/soc';

Violation _live(String ruleId, String file, int line, String message) =>
    Violation(
      engineId: ruleId.startsWith('cdc/') ? 'cdc' : 'verilator',
      ruleId: ruleId,
      severity: Severity.warning,
      message: message,
      location: SourceLocation(file: '$_root/$file', line: line, column: 1),
    );

final _liveRun = <Violation>[
  _live(
    'cdc/unsync-multi-bit',
    'test/fixtures/verilog/cdc/consumer.v',
    2,
    '8-bit bus `data` crosses clk_a → clk_b with no synchronizer. The '
        'destination can latch a mix of old and new bits, a value never '
        'present in the source domain.',
  ),
  _live(
    'cdc/summary',
    'test/fixtures/verilog/cdc/soc_top.v',
    1,
    'CDC analyzed 2 clock domain(s) (clk_a, clk_b) and found 2 crossing(s), '
        '1 unsafe.',
  ),
  _live(
    'cdc/analysis-note',
    'test/fixtures/verilog/cdc/sync2.v',
    1,
    'only 1 clock domain(s) found, so no crossings are possible',
  ),
  _live(
    'cdc/summary',
    'test/fixtures/verilog/cdc/sync2.v',
    1,
    'CDC analyzed 1 clock domain(s) (clk) and found 0 crossing(s), 0 unsafe.',
  ),
  _live(
    'cdc/per-bit-sync-bus',
    'rtl/cdc_bridge.v',
    44,
    '8-bit bus `status` crosses clk_a → clk_b with a separate two-flop '
        'synchronizer per bit. Each bit is safe, but the bus is not. Bits can '
        'resolve in different cycles and the receiver sees a value that never '
        'existed. Use a handshake or an async FIFO.',
  ),
  _live(
    'cdc/combo-in-sync',
    'rtl/cdc_bridge.v',
    60,
    'Combinational logic inside the synchronizer between clk_a and clk_b. The '
        'two-flop chain no longer provides the settling time it exists for.',
  ),
  _live(
    'cdc/analysis-note',
    'rtl/cdc_bridge.v',
    1,
    'u_bridge.shadow: register with no CLK connection',
  ),
  _live(
    'verilator/WIDTHTRUNC',
    'rtl/cdc_bridge.v',
    12,
    'Operator ASSIGNW expects 4 bits on the Assign RHS — but the RHS '
        'generates 8 bits.',
  ),
];

Future<LintBaseline> _readFixture() async {
  final read = await const CliBaselineReader().read(p.absolute(_fixture));
  expect(read.error, isNull);
  return read.baseline!;
}

void main() {
  group('a LintCrux 1.2 baseline after the CDC rewording', () {
    test('the fixture is a 1.2 baseline in the 1.2 words', () async {
      final raw = await File(_fixture).readAsString();
      // Four CDC messages in 1.2 words plus the engine message that keeps its
      // own em dash.
      expect('—'.allMatches(raw), hasLength(5));
      final json = jsonDecode(raw) as Map<String, dynamic>;
      expect(json['version'], 2);
      final entries = (json['frozenViolations'] as List<dynamic>)
          .cast<Map<String, dynamic>>();
      expect(entries, hasLength(8));
      // Its stored fingerprints are the ones the scheme gives over the stored
      // fields: the derivation the fixture was built with agrees with the
      // product's own hash, so the fixture is what 1.2 would have written.
      for (final e in entries) {
        expect(
          BaselineFingerprint.forProject(
            ruleId: e['ruleId'] as String,
            filePath: e['filePath'] as String,
            message: e['message'] as String,
            projectRoot: json['projectPath'] as String,
          ),
          e['fingerprint'],
          reason: e['message'] as String,
        );
      }
    });

    test('matches the reworded findings: 0 new, 0 resolved', () async {
      final baseline = await _readFixture();
      final delta = BaselineFilter.classify(
        current: _liveRun,
        baseline: baseline,
        projectRoot: _root,
      );
      expect(
        delta.newViolations.map((v) => '${v.ruleId}: ${v.message}'),
        isEmpty,
      );
      expect(delta.persistingViolations, hasLength(_liveRun.length));
      expect(delta.resolvedViolations, isEmpty);
    });

    test('a reworded entry is read in the 2.0 words and fingerprint', () async {
      final baseline = await _readFixture();
      for (final entry in baseline.frozenViolations) {
        // The engine's own message is not LintCrux's to reword.
        if (!entry.ruleId.startsWith('cdc/')) continue;
        expect(
          entry.message,
          isNot(contains('—')),
          reason: '${entry.ruleId} is still in 1.2 words',
        );
      }
      final byRule = <String, BaselineViolation>{
        for (final entry in baseline.frozenViolations)
          if (_newFingerprints.containsKey(entry.ruleId) &&
              !_unchanged.containsKey(entry.message))
            entry.ruleId: entry,
      };
      expect(byRule.keys, unorderedEquals(_newFingerprints.keys));
      for (final MapEntry(key: rule, value: fp) in _newFingerprints.entries) {
        expect(byRule[rule]!.fingerprint, fp, reason: rule);
      }
      // The respelled summaries: read in "analyzed", keyed to those words.
      for (final MapEntry(key: message, value: fp)
          in _respelledSummaries.entries) {
        final entry = baseline.frozenViolations.singleWhere(
          (v) => v.message == message,
        );
        expect(entry.ruleId, 'cdc/summary');
        expect(entry.fingerprint, fp, reason: message);
      }
      expect(
        baseline.frozenViolations.where((v) => v.message.contains('analysed')),
        isEmpty,
      );
    });

    test(
      'every entry whose message did not change keeps its fingerprint',
      () async {
        final baseline = await _readFixture();
        for (final MapEntry(key: message, value: fp) in _unchanged.entries) {
          final entry = baseline.frozenViolations.singleWhere(
            (v) => v.message == message,
          );
          expect(entry.fingerprint, fp, reason: message);
        }
      },
    );

    test('an entry whose stored fingerprint does not check out is kept', () {
      // A hand-edited entry: 1.2 words, but a fingerprint that is not theirs.
      // It must not be re-keyed to match the finding the words describe.
      const tampered = BaselineViolation(
        fingerprint: '0000000000000000',
        ruleId: 'cdc/analysis-note',
        filePath: '/srv/soc/test/fixtures/verilog/cdc/sync2.v',
        line: 1,
        message: 'only 1 clock domain(s) found — no crossings possible',
      );
      expect(tampered.withCurrentWording('/srv/soc'), same(tampered));
    });

    test('an old phrase inside another rule or message is not touched', () {
      const otherRule = BaselineViolation(
        fingerprint: 'c6e66c69cd49ba8c',
        ruleId: 'verilator/WIDTHTRUNC',
        filePath: '/srv/soc/rtl/cdc_bridge.v',
        line: 12,
        message: 'only 1 clock domain(s) found — no crossings possible',
      );
      expect(otherRule.withCurrentWording('/srv/soc'), same(otherRule));
    });

    test('a 1.2 bookmark on a reworded finding still finds it', () {
      const old = 'only 1 clock domain(s) found — no crossings possible';
      const file = '/srv/soc/test/fixtures/verilog/cdc/sync2.v';
      final bookmark = BookmarkedViolation(
        id: 'b-1',
        fingerprint: '281728b4d721109a',
        ruleId: 'cdc/analysis-note',
        filePath: file,
        lineNumber: 1,
        snippet: old,
        createdAt: DateTime.utc(2026, 11, 20),
        updatedAt: DateTime.utc(2026, 11, 20),
        note: 'check the clock wiring',
      );
      final upgraded = bookmark.withProjectFingerprint('/srv/soc');
      expect(upgraded.fingerprint, _newFingerprints['cdc/analysis-note']);
      expect(
        upgraded.snippet,
        'only 1 clock domain(s) found, so no crossings are possible',
      );
      expect(upgraded.note, 'check the clock wiring');
      expect(upgraded.id, 'b-1');

      final tampered = bookmark.copyWith(fingerprint: '0000000000000000');
      expect(tampered.withProjectFingerprint('/srv/soc'), same(tampered));
    });
  });

  group('against the real CDC engine', () {
    late bool yosysAvailable;

    setUpAll(() async {
      final probe = await YosysAvailabilityService(
        runner: const DefaultProcessRunner(),
      ).probe();
      yosysAvailable = probe.isAvailable;
    });

    Future<List<Violation>> run(String top, List<String> files) => CdcEngine()
        .run(
          LintRunRequest(
            sourceFiles: <String>[
              for (final f in files) p.absolute('test/fixtures/verilog/cdc/$f'),
            ],
            binary: const EngineBinaryConfig.system(),
            language: HdlLanguage.verilog,
            topModule: top,
            projectRoot: Directory.current.path,
          ),
        )
        .toList();

    // The 1.2 baseline holds two runs: the capstone design (soc_top) and its
    // two-flop synchronizer analysed on its own (sync2). The capstone gives
    // 0 new. sync2 alone is the shape of #66: its input `d` reaches the first
    // stage of a synchronizer, so from 2.1 it is an asynchronous input and
    // the run finds the crossing that 1.2 and 2.0 called impossible. That is
    // the one change: its summary is new, and the old summary and the
    // `only 1 clock domain(s)` note are resolved (R-lintcrux-66-2).
    test('the 1.2 baseline gives 0 new on the CDC fixtures, except the '
        'summary of the synchronizer analysed on its own', () async {
      if (!yosysAvailable) {
        markTestSkipped('yosys not on PATH');
        return;
      }
      final capstone = await run('soc_top', <String>[
        'soc_top.v',
        'producer.v',
        'consumer.v',
        'sync2.v',
      ]);
      final alone = await run('sync2', <String>['sync2.v']);
      final findings = <Violation>[...capstone, ...alone];
      expect(
        findings.map((v) => v.ruleId),
        containsAll(<String>['cdc/unsync-multi-bit', 'cdc/summary']),
      );
      for (final v in findings) {
        expect(v.message, isNot(contains('—')), reason: v.ruleId);
      }
      final delta = BaselineFilter.classify(
        current: findings,
        baseline: await _readFixture(),
        projectRoot: Directory.current.path,
      );
      final aloneSummary = alone.singleWhere((v) => v.ruleId == 'cdc/summary');
      expect(
        aloneSummary.message,
        startsWith(
          'CDC analyzed 1 clock domain(s) (clk) and found 1 crossing(s), 0 '
          'unsafe. Top-level inputs: 1 asynchronous (`d`, inferred from a '
          'synchronizer)',
        ),
      );
      expect(delta.newViolations, <Violation>[aloneSummary]);
      expect(delta.persistingViolations, hasLength(findings.length - 1));
      // The fixture also holds entries neither run reports; of sync2's own,
      // the summary and the note are the ones resolved.
      expect(
        <String>[
          for (final v in delta.resolvedViolations)
            if (v.filePath.endsWith('/sync2.v')) v.ruleId,
        ],
        unorderedEquals(<String>['cdc/summary', 'cdc/analysis-note']),
      );
    });
  });
}
