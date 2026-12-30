// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_liberty/crux_liberty.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/liberty/liberty_diff.dart';

import '../engines/liberty/liberty_fixture_support.dart';

/// The library diff against `test/fixtures/liberty/README.md` ("Library
/// diff") and `diff/expected.txt`, both written before the code.
void main() {
  final oldLib = fixture('diff/old.lib');
  final newLib = fixture('diff/new.lib');

  List<String> texts(LibertyDiffResult r) => <String>[
    for (final pair in r.pairs)
      for (final c in pair.changes) '  ${c.text}',
  ];

  test('old.lib to new.lib: the seven changes of expected.txt', () {
    final result = diffLibertyPaths(oldLib, newLib);
    final expected = File(fixture('diff/expected.txt')).readAsLinesSync();
    expect(<String>[...texts(result), '${result.total} changes'], expected);
  });

  test('the changes carry their kinds, numbers and places', () {
    final changes = diffLibertyPaths(oldLib, newLib).pairs.single.changes;
    expect(changes.map((c) => c.kind), <LibertyChangeKind>[
      LibertyChangeKind.unit,
      LibertyChangeKind.cellRemoved,
      LibertyChangeKind.cellAdded,
      LibertyChangeKind.pinAdded,
      LibertyChangeKind.function,
      LibertyChangeKind.area,
      LibertyChangeKind.leakage,
    ]);
    final leakage = changes.last;
    expect(leakage.cell, 'NAND2');
    expect(leakage.unit, 'W');
    expect(leakage.oldValue, closeTo(2.0e-9, 1e-21));
    expect(leakage.newValue, closeTo(2.5e-9, 1e-21));
    expect(leakage.relativeChange, closeTo(0.25, 1e-12));
    expect(leakage.oldAt?.file, oldLib);
    expect(leakage.newAt?.file, newLib);
    final area = changes[5];
    expect(area.oldValue, 3.75);
    expect(area.newValue, 4.0);
    expect(area.unit, isNull);
  });

  test('leakage_power groups: the A&B group changed by +20%, nothing else', () {
    final result = diffLibertyPaths(
      fixture('diff/old_groups.lib'),
      fixture('diff/new_groups.lib'),
    );
    final changes = result.pairs.single.changes;
    expect(changes, hasLength(1));
    expect(changes.single.kind, LibertyChangeKind.leakageGroup);
    expect(changes.single.text, contains('when "A&B"'));
    expect(changes.single.text, contains('related_pg_pin VDD'));
    expect(changes.single.text, endsWith('(+20%)'));
  });

  test('directories pair files by name and report the unpaired', () {
    final result = diffLibertyPaths(
      fixture('diff/dir_old'),
      fixture('diff/dir_new'),
    );
    expect(result.pairs, hasLength(1));
    expect(result.pairs.single.changes, isEmpty);
    expect(result.unpaired, hasLength(1));
    expect(result.unpaired.single.name, 'extra.lib');
    expect(result.unpaired.single.onlyInOld, isTrue);
    expect(result.total, 1);
  });

  test('a bus member function change is listed (README, banks/)', () {
    final tt = fixture('banks/banks_tt.lib');
    final ss = fixture('banks/banks_ss.lib');
    final changes = diffLibertyPaths(tt, ss).pairs.single.changes;
    expect(changes, hasLength(1));
    final change = changes.single;
    expect(change.kind, LibertyChangeKind.function);
    expect(change.cell, 'BUS2');
    expect(change.pin, 'Y[1]');
    expect(change.oldText, 'A[1]');
    expect(change.newText, '!A[1]');
    expect(change.oldAt?.file, tt);
    expect(change.oldAt?.line, lineOf(tt, 'tt-BUS2-Y1-function'));
    expect(change.newAt?.file, ss);
    expect(change.newAt?.line, lineOf(ss, 'ss-BUS2-Y1-function'));
  });

  test('two directories with Liberty files only below the top level are '
      'refused, never "no change"', () {
    final tmp = Directory.systemTemp.createTempSync('liberty_diff_nested_');
    addTearDown(() => tmp.deleteSync(recursive: true));
    Directory('${tmp.path}/old/lib').createSync(recursive: true);
    Directory('${tmp.path}/new/lib').createSync(recursive: true);
    File(oldLib).copySync('${tmp.path}/old/lib/a.lib');
    File(newLib).copySync('${tmp.path}/new/lib/a.lib');
    expect(
      () => diffLibertyPaths('${tmp.path}/old', '${tmp.path}/new'),
      throwsA(
        isA<LibertyDiffInputException>()
            .having((e) => e.usage, 'usage', false)
            .having((e) => e.code, 'code', 'liberty_diff.no_liberty_files'),
      ),
    );
  });

  test('identical files: no change', () {
    final cells = fixture('diff/dir_old/cells.lib');
    expect(
      diffLibertyPaths(cells, fixture('diff/dir_new/cells.lib')).total,
      0,
    );
  });

  test('an unreadable file throws the parse error', () {
    expect(
      () => diffLibertyPaths(fixture('broken.lib'), oldLib),
      throwsA(isA<LibertyParseException>()),
    );
  });

  test('a missing path and a file against a directory are refused', () {
    expect(
      () => diffLibertyPaths(fixture('diff/nowhere.lib'), oldLib),
      throwsA(
        isA<LibertyDiffInputException>().having((e) => e.usage, 'usage', false),
      ),
    );
    expect(
      () => diffLibertyPaths(fixture('diff/dir_old'), oldLib),
      throwsA(
        isA<LibertyDiffInputException>().having((e) => e.usage, 'usage', true),
      ),
    );
  });

  test('numbers print with six significant digits, zeros dropped', () {
    expect(formatLibertyNumber(4), '4');
    expect(formatLibertyNumber(3.75), '3.75');
    expect(formatLibertyNumber(2.5e-9), '2.5e-9');
    expect(formatLibertyNumber(1500 * 1e-12), '1.5e-9');
    expect(formatLibertyPercent(0.25), '+25%');
    expect(formatLibertyPercent((4 - 3.75) / 3.75), '+6.67%');
    expect(formatLibertyPercent(-0.5), '-50%');
  });

  group('mutation proof', () {
    test('without unit normalisation, INV leakage is reported changed', () {
      final changes = diffLibertyPaths(
        oldLib,
        newLib,
        options: const LibertyDiffOptions(normaliseLeakageUnits: false),
      ).pairs.single.changes;
      expect(
        changes.where(
          (c) => c.kind == LibertyChangeKind.leakage && c.cell == 'INV',
        ),
        hasLength(1),
      );
    });

    test('without the truth-table compare, INV function is reported', () {
      final changes = diffLibertyPaths(
        oldLib,
        newLib,
        options: const LibertyDiffOptions(compareFunctionsByTruthTable: false),
      ).pairs.single.changes;
      expect(
        changes.where(
          (c) => c.kind == LibertyChangeKind.function && c.cell == 'INV',
        ),
        hasLength(1),
      );
    });
  });
}
