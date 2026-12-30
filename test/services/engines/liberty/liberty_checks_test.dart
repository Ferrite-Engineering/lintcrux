// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';
import 'package:path/path.dart' as p;

import 'liberty_fixture_support.dart';

/// The complete expected sets of `test/fixtures/liberty/README.md`, run
/// through the checks. A finding the README does not list fails the test as
/// surely as a missing one: each comparison is of the whole set.
void main() {
  final tt = fixture('fx_tt.lib');
  final ss = fixture('fx_ss.lib');
  final ff = fixture('fx_ff.lib');

  List<LibertyFinding> run(Map<String, List<String>> groups) =>
      checkLibertyGroups(groups);

  group('three corners of fx', () {
    test('the 16 findings of the README table, and no other', () {
      final findings = run(<String, List<String>>{
        'default': <String>[tt, ss, ff],
      });
      expect(findings, hasLength(16));
      expect(sorted(asExpected(findings)), sorted(threeCornerExpected()));
    });

    test('cross-corner findings cite the reference line as related', () {
      final findings = run(<String, List<String>>{
        'default': <String>[tt, ss, ff],
      });
      LibertyFinding find(String file, String marker) => findings.singleWhere(
        (f) => f.place.file == file && f.place.line == lineOf(file, marker),
      );
      expect(find(ss, 'ss-NAND2-B').related, <LibertyPlace>[
        LibertyPlace(tt, lineOf(tt, 'tt-NAND2-B')),
      ]);
      expect(find(ff, 'ff-INV-Y-function').related, <LibertyPlace>[
        LibertyPlace(tt, lineOf(tt, 'tt-INV-Y-function')),
      ]);
      final pg = findings.singleWhere(
        (f) => f.ruleId == LibertyRules.pgPinMismatch && f.place.file == ss,
      );
      expect(pg.related, <LibertyPlace>[
        LibertyPlace(tt, lineOf(tt, 'tt-DFF-VGND')),
      ]);
      expect(pg.group, 'default');
    });

    test('severities follow the rule table', () {
      final findings = run(<String, List<String>>{
        'default': <String>[tt, ss, ff],
      });
      Severity of(String rule) =>
          findings.firstWhere((f) => f.ruleId == rule).severity;
      expect(of(LibertyRules.pinMismatch), Severity.error);
      expect(of(LibertyRules.pgPinMismatch), Severity.error);
      expect(of(LibertyRules.cellMissingFromCorner), Severity.warning);
      expect(of(LibertyRules.cellAttributeMismatch), Severity.warning);
      expect(of(LibertyRules.missingRelatedPowerPin), Severity.warning);
      expect(of(LibertyRules.unknownRelatedPin), Severity.error);
      expect(of(LibertyRules.functionUnparseable), Severity.error);
      expect(of(LibertyRules.functionUnknownName), Severity.error);
      expect(of(LibertyRules.duplicateCell), Severity.warning);
    });

    test('the gzipped reference corner gives the same 16, at the .gz', () {
      final dir = Directory.systemTemp.createTempSync('liberty_gz_');
      addTearDown(() => dir.deleteSync(recursive: true));
      final gz = p.join(dir.path, 'fx_tt.lib.gz');
      File(gz).writeAsBytesSync(gzip.encode(File(tt).readAsBytesSync()));
      final findings = run(<String, List<String>>{
        'default': <String>[gz, ss, ff],
      });
      expect(sorted(asExpected(findings)), sorted(threeCornerExpected(tt: gz)));
    });
  });

  group('the other runs', () {
    test('fx_tt alone: single-corner and the five per-file findings', () {
      final findings = run(<String, List<String>>{
        'default': <String>[tt],
      });
      expect(
        sorted(asExpected(findings)),
        sorted(<Expected>[
          at(LibertyRules.singleCorner, tt, 'tt-library'),
          ...ttPerFileExpected(),
        ]),
      );
      final note = findings.singleWhere(
        (f) => f.ruleId == LibertyRules.singleCorner,
      );
      expect(note.severity, Severity.note);
    });

    test('fx_tt with other.lib: group-mismatch, no missing cells', () {
      final other = fixture('other.lib');
      final findings = run(<String, List<String>>{
        'default': <String>[tt, other],
      });
      expect(
        sorted(asExpected(findings)),
        sorted(<Expected>[
          at(LibertyRules.groupMismatch, other, 'other-library'),
          ...ttPerFileExpected(),
        ]),
      );
      final mismatch = findings.singleWhere(
        (f) => f.ruleId == LibertyRules.groupMismatch,
      );
      expect(mismatch.message, contains('other.lib'));
      expect(mismatch.message, contains('fx_tt.lib'));
      expect(mismatch.related, <LibertyPlace>[
        LibertyPlace(tt, lineOf(tt, 'tt-library')),
      ]);
    });

    test('fx_tt with broken.lib: parse-failed, no cross-corner finding', () {
      final broken = fixture('broken.lib');
      final findings = run(<String, List<String>>{
        'default': <String>[tt, broken],
      });
      final failed = findings
          .where((f) => f.ruleId == LibertyRules.parseFailed)
          .toList();
      expect(failed, hasLength(1));
      expect(failed.single.place.file, broken);
      expect(failed.single.analysisFailed, isTrue);
      expect(
        sorted(asExpected(findings.where((f) => f != failed.single))),
        sorted(ttPerFileExpected()),
      );
    });

    test('nopg.lib alone: single-corner only', () {
      final nopg = fixture('nopg.lib');
      final findings = run(<String, List<String>>{
        'default': <String>[nopg],
      });
      expect(findings.map((f) => f.ruleId), <String>[
        LibertyRules.singleCorner,
      ]);
    });
  });

  group('grouping', () {
    final stdTt = fixture('groups/std_tt.lib');
    final stdSs = fixture('groups/std_ss.lib');
    final sram = fixture('groups/sram.lib');

    test('declared groups: one single-corner note for macro, nothing else', () {
      final findings = run(<String, List<String>>{
        'std': <String>[stdTt, stdSs],
        'macro': <String>[sram],
      });
      expect(asExpected(findings), <Expected>[
        at(LibertyRules.singleCorner, sram, 'sram-library'),
      ]);
      expect(findings.single.group, 'macro');
    });

    test('one group of all three: group-mismatch naming std_tt and sram', () {
      final findings = run(<String, List<String>>{
        'default': <String>[stdTt, stdSs, sram],
      });
      expect(asExpected(findings), <Expected>[
        at(LibertyRules.groupMismatch, sram, 'sram-library'),
      ]);
      expect(findings.single.message, contains('std_tt.lib'));
      expect(findings.single.message, contains('sram.lib'));
    });
  });

  group('rules', () {
    test('LibertyRules.all lists every rule of liberty.json, in order', () {
      final json = File('lib/data/rules/liberty.json').readAsStringSync();
      final ids = RegExp(
        '"id": "([a-z-]+)"',
      ).allMatches(json).map((m) => m.group(1)).toList();
      expect(ids, LibertyRules.all);
    });

    test('functions over more than 16 variables are compared as text', () {
      final names = <String>[for (var i = 0; i < 17; i++) 'I$i'];
      final a = names.join('&');
      final b = names.reversed.join('&');
      expect(libertyFunctionsEqual(a, a), isTrue);
      // Equal as functions, but past the truth-table bound the texts differ.
      expect(libertyFunctionsEqual(a, b), isFalse);
      expect(libertyFunctionsEqual('!(A&B)', '!A+!B'), isTrue);
      expect(libertyFunctionsEqual('A', '!A'), isFalse);
    });
  });
}
