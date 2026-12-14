// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/models/baseline_violation.dart';
import 'package:lintcrux/domain/models/lint_baseline.dart';
import 'package:path/path.dart' as p;

void main() {
  group('LintBaseline', () {
    const bv1 = BaselineViolation(
      fingerprint: 'fp1',
      ruleId: 'verilator/UNUSEDSIGNAL',
      filePath: '/abs/cpu.sv',
      line: 42,
      message: 'msg 1',
    );
    const bv2 = BaselineViolation(
      fingerprint: 'fp2',
      ruleId: 'verilator/UNDRIVEN',
      filePath: '/abs/alu.sv',
      line: 7,
      message: 'msg 2',
    );

    test('constructor sets defaults; frozenCount mirrors list length', () {
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25, 12),
        projectPath: '/abs/project',
        frozenViolations: const [bv1, bv2],
      );
      expect(b.version, LintBaseline.currentVersion);
      expect(b.createdBy, isNull);
      expect(b.frozenCount, 2);
    });

    test('fingerprintSet collects all fingerprints', () {
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25),
        projectPath: '/p',
        frozenViolations: const [bv1, bv2],
      );
      expect(b.fingerprintSet, equals({'fp1', 'fp2'}));
    });

    test('copyWith replaces only the named fields', () {
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25),
        projectPath: '/p',
        frozenViolations: const [bv1],
        createdBy: 'mfink',
      );
      final c = b.copyWith(baselineId: 'b-2');
      expect(c.baselineId, 'b-2');
      expect(c.createdBy, 'mfink');
      expect(c.frozenViolations, equals(const [bv1]));
    });

    test('copyWith with clearCreatedBy removes the author tag', () {
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25),
        projectPath: '/p',
        frozenViolations: const [bv1],
        createdBy: 'mfink',
      );
      final c = b.copyWith(clearCreatedBy: true);
      expect(c.createdBy, isNull);
    });

    test('toJson / fromJson round-trip preserves all fields', () {
      // A path in this platform's own absolute form: on Windows the rooted
      // '/abs/project' gains a drive and backslashes when it is read back.
      final dir = p.normalize(p.absolute('abs', 'project'));
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25, 12, 30),
        projectPath: dir,
        frozenViolations: const [bv1, bv2],
        createdBy: 'mfink',
      );
      final round = LintBaseline.fromJson(
        b.toJson(baselineDir: dir),
        baselineDir: dir,
      );
      expect(round, equals(b));
    });

    test(
      'round-trip without createdBy omits the field cleanly',
      () {
        final b = LintBaseline(
          baselineId: 'b-1',
          createdAt: DateTime.utc(2026, 5, 25),
          projectPath: '/abs/project',
          frozenViolations: const [bv1],
        );
        final json = b.toJson();
        expect(json.containsKey('createdBy'), isFalse);
        final round = LintBaseline.fromJson(json);
        expect(round.createdBy, isNull);
      },
    );

    group('portable file', () {
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25),
        projectPath: '/Users/alice/soc',
        createdBy: 'alice',
        frozenViolations: const [
          BaselineViolation(
            fingerprint: 'f1',
            ruleId: 'r',
            filePath: '/Users/alice/soc/rtl/a.sv',
            line: 3,
            message: 'see /Users/alice/soc/rtl/b.sv',
          ),
          BaselineViolation(
            fingerprint: 'f2',
            ruleId: 'r',
            filePath: '<module:top>',
            line: 1,
            message: 'm',
          ),
        ],
      );

      test('writes the project path relative to the baseline file', () {
        expect(b.toJson(baselineDir: '/Users/alice/soc')['projectPath'], '.');
        expect(
          b.toJson(baselineDir: '/Users/alice/soc/ci')['projectPath'],
          '..',
        );
        expect(b.toJson()['projectPath'], '.');
      });

      test('writes no absolute path', () {
        final text = jsonEncode(b.toJson(baselineDir: '/Users/alice/soc'));
        expect(text, isNot(contains('/Users/alice')));
        final entries =
            b.toJson(baselineDir: '/Users/alice/soc')['frozenViolations']!
                as List<Object?>;
        final first = entries.first! as Map<String, Object?>;
        expect(first['filePath'], 'rtl/a.sv');
        expect(first['message'], 'see rtl/b.sv');
        final second = entries.last! as Map<String, Object?>;
        expect(second['filePath'], '<module:top>');
      });

      test('reads back against the directory it is read from', () {
        final json = b.toJson(baselineDir: '/Users/alice/soc');
        final elsewhere = LintBaseline.fromJson(
          json,
          baselineDir: '/work/ci/soc',
        );
        expect(elsewhere.projectPath, p.normalize(p.absolute('/work/ci/soc')));
        expect(elsewhere.fingerprintSet, <String>{'f1', 'f2'});
      });

      test('an older file with an absolute path reads as before', () {
        final old = LintBaseline.fromJson(const <String, dynamic>{
          'version': 2,
          'baselineId': 'b',
          'createdAt': '2026-05-25T00:00:00Z',
          'createdBy': 'dev',
          'projectPath': '/srv/soc',
          'frozenViolations': <Map<String, dynamic>>[],
        }, baselineDir: '/work/ci/soc');
        expect(old.projectPath, '/srv/soc');
        expect(old.createdBy, 'dev');
      });
    });

    test('fromJson rejects an unsupported schema version', () {
      expect(
        () => LintBaseline.fromJson(const <String, dynamic>{
          'version': 99,
          'baselineId': 'b-1',
          'createdAt': '2026-05-25T00:00:00Z',
          'projectPath': '/p',
          'frozenViolations': <Map<String, dynamic>>[],
        }),
        throwsA(
          isA<FormatException>().having(
            (e) => e.message,
            'message',
            contains('schema version: 99'),
          ),
        ),
      );
    });

    group('version 1 migration', () {
      Map<String, dynamic> v1({String projectPath = '/Users/alice/soc'}) =>
          <String, dynamic>{
            'version': 1,
            'baselineId': 'legacy',
            'createdAt': '2026-05-25T00:00:00Z',
            'projectPath': projectPath,
            'frozenViolations': <Map<String, dynamic>>[
              <String, dynamic>{
                'fingerprint': BaselineFingerprint.compute(
                  ruleId: 'verilator/UNUSEDSIGNAL',
                  filePath: '/Users/alice/soc/rtl/cpu.sv',
                  message: 'msg 1',
                ),
                'ruleId': 'verilator/UNUSEDSIGNAL',
                'filePath': '/Users/alice/soc/rtl/cpu.sv',
                'line': 42,
                'message': 'msg 1',
              },
            ],
          };

      test('recomputes every fingerprint against projectPath', () {
        final b = LintBaseline.fromJson(v1());
        expect(b.version, LintBaseline.currentVersion);
        expect(
          b.frozenViolations.single.fingerprint,
          BaselineFingerprint.forProject(
            ruleId: 'verilator/UNUSEDSIGNAL',
            filePath: '/home/runner/work/soc/soc/rtl/cpu.sv',
            message: 'msg 1',
            projectRoot: '/home/runner/work/soc/soc',
          ),
        );
      });

      test('keeps every other field', () {
        final entry = LintBaseline.fromJson(v1()).frozenViolations.single;
        expect(entry.filePath, '/Users/alice/soc/rtl/cpu.sv');
        expect(entry.line, 42);
        expect(entry.message, 'msg 1');
      });

      test('writes back as the current version', () {
        final json = LintBaseline.fromJson(
          v1(),
        ).toJson(baselineDir: '/Users/alice/soc');
        expect(json['version'], LintBaseline.currentVersion);
        final back = LintBaseline.fromJson(
          json,
          baselineDir: '/Users/alice/soc',
        );
        expect(back.fingerprintSet, LintBaseline.fromJson(v1()).fingerprintSet);
        expect(back.projectPath, p.normalize(p.absolute('/Users/alice/soc')));
      });
    });

    test('fromJson rejects a missing baselineId', () {
      expect(
        () => LintBaseline.fromJson(const <String, dynamic>{
          'version': 1,
          'createdAt': '2026-05-25T00:00:00Z',
          'projectPath': '/p',
          'frozenViolations': <Map<String, dynamic>>[],
        }),
        throwsA(isA<FormatException>()),
      );
    });

    test('equality is field-based', () {
      final a = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25),
        projectPath: '/p',
        frozenViolations: const [bv1, bv2],
      );
      final b = LintBaseline(
        baselineId: 'b-1',
        createdAt: DateTime.utc(2026, 5, 25),
        projectPath: '/p',
        frozenViolations: const [bv1, bv2],
      );
      final c = a.copyWith(baselineId: 'different');
      expect(a, equals(b));
      expect(a.hashCode, equals(b.hashCode));
      expect(a, isNot(equals(c)));
    });
  });
}
