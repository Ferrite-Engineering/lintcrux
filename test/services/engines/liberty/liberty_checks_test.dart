// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_liberty/crux_liberty.dart';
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

  group('storage banks and bus members (README, banks/)', () {
    final banksTt = fixture('banks/banks_tt.lib');
    final banksSs = fixture('banks/banks_ss.lib');

    test('the one finding of the README table, and no other', () {
      final findings = run(<String, List<String>>{
        'default': <String>[banksTt, banksSs],
      });
      expect(asExpected(findings), <Expected>[
        at(LibertyRules.pinMismatch, banksSs, 'ss-BUS2-Y1-function'),
      ]);
      expect(findings.single.related, <LibertyPlace>[
        LibertyPlace(banksTt, lineOf(banksTt, 'tt-BUS2-Y1-function')),
      ]);
      expect(findings.single.pin, 'Y[1]');
    });

    // In Liberty a pin declared inside a bus or bundle takes every attribute
    // it does not give from its group (the bus's `direction`, `clock` and
    // its bit of the bus `function`), so a member that spells out what its
    // group already says is the same pin as one that does not.
    test('a member inherits direction, clock and function from its bus', () {
      String lib(String name, String member) =>
          '''
library ($name) {
  type (bus2) { base_type : array ; data_type : bit ; bit_width : 2 ;
    bit_from : 1 ; bit_to : 0 ; downto : true ; }
  cell (REG2) {
    bus (C) {
      bus_type : bus2 ;
      direction : input ;
      clock : true ;
      pin (C[0]) { $member }
    }
    bus (Y) {
      bus_type : bus2 ;
      direction : output ;
      function : "C" ;
      pin (Y[0]) { $member }
    }
  }
}
''';
      final libraries = <String, LibertyLibrary>{
        'a.lib': LibertyParser.parseString(
          lib('a', 'max_capacitance : 0.1 ;'),
          path: 'a.lib',
        ),
        // The same pins, with the members repeating their bus's direction
        // and clock, and Y[0] its bit of the bus function.
        'b.lib': LibertyParser.parseString(
          lib('b', 'direction : input ; clock : true ;').replaceFirst(
            'pin (Y[0]) { direction : input ; clock : true ; }',
            'pin (Y[0]) { direction : output ; function : "C[0]" ; }',
          ),
          path: 'b.lib',
        ),
      };
      final findings = checkLibertyGroups(
        <String, List<String>>{
          'default': <String>['a.lib', 'b.lib'],
        },
        read: (path) => LibertyRead.library(libraries[path]!),
      );
      expect(
        findings.where((f) => f.ruleId == LibertyRules.pinMismatch),
        isEmpty,
        reason: findings.map((f) => f.message).join('\n'),
      );
    });

    test('each corner on its own: a single-corner note only', () {
      for (final file in <String>[banksTt, banksSs]) {
        final findings = run(<String, List<String>>{
          'default': <String>[file],
        });
        expect(
          findings.map((f) => f.ruleId),
          <String>[LibertyRules.singleCorner],
          reason: '$file: ${findings.map((f) => f.message).join('\n')}',
        );
      }
    });
  });

  group('several storage groups in one cell (README, storage/)', () {
    final storage = fixture('storage/storage_tt.lib');

    test('a misspelled state variable is found; valid ones are not', () {
      final findings = run(<String, List<String>>{
        'default': <String>[storage],
      });
      expect(
        sorted(asExpected(findings)),
        sorted(<Expected>[
          at(LibertyRules.singleCorner, storage, 'st-library'),
          at(LibertyRules.functionUnknownName, storage, 'st-TWOFF-Q1-function'),
          at(LibertyRules.functionUnknownName, storage, 'st-BANKFF-Q-function'),
        ]),
      );
      final two = findings.singleWhere(
        (f) => f.place.line == lineOf(storage, 'st-TWOFF-Q1-function'),
      );
      expect(two.message, contains('`IQ11`'));
      expect(two.message, isNot(contains('`IQ0`')));
      final bank = findings.singleWhere(
        (f) => f.place.line == lineOf(storage, 'st-BANKFF-Q-function'),
      );
      expect(bank.message, contains('`XX`'));
      expect(bank.message, isNot(contains('`IQ`')));
      expect(bank.message, isNot(contains('`X`')));
    });

    test('a cell without state names stays unchecked', () {
      // A cell as an older cache gave it: other storage, but no names.
      final library = LibertyLibrary(
        path: 'old.lib',
        cells: <LibertyCell>[
          LibertyCell(
            name: 'OLD',
            ports: const <LibertyPort>[
              LibertyPort(name: 'Q', direction: LibertyPortDirection.output),
            ],
            hasOtherStorage: true,
            pins: <LibertyPin>[
              LibertyPin(
                name: 'Q',
                group: 'pin',
                line: 3,
                attributes: const <String, String>{'function': 'IQ0'},
                attributeLines: const <String, int>{'function': 3},
              ),
            ],
          ),
        ],
      );
      final findings = checkLibertyGroups(
        <String, List<String>>{
          'default': <String>['old.lib'],
        },
        read: (path) => LibertyRead.library(library),
      );
      expect(
        findings.where((f) => f.ruleId == LibertyRules.functionUnknownName),
        isEmpty,
      );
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
