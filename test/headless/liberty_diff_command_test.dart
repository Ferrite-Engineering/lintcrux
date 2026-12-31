// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/lintcrux_cli.dart';
import 'package:lintcrux/headless/liberty_diff_command.dart';

import '../services/engines/liberty/liberty_fixture_support.dart';

/// `lintcrux liberty-diff` through the command line: text, the `--json`
/// envelope, and the exit codes of the suite's new-subcommand column.
void main() {
  late List<String> out;
  late List<String> err;

  setUp(() {
    out = <String>[];
    err = <String>[];
  });

  Future<int> run(List<String> args) =>
      LintcruxCli(installSignalReaper: false).run(
        args,
        stdoutSink: out.add,
        stderrSink: err.add,
      );

  Map<String, Object?> document() =>
      jsonDecode(out.join('\n')) as Map<String, Object?>;

  final oldLib = fixture('diff/old.lib');
  final newLib = fixture('diff/new.lib');

  test('is a subcommand', () {
    expect(LintcruxCli.subcommands, contains(kLibertyDiffCommand));
  });

  test('text: a header, the changes of expected.txt, exit 0', () async {
    final code = await run(<String>[kLibertyDiffCommand, oldLib, newLib]);
    expect(code, 0, reason: err.join('\n'));
    expect(out.first, '$oldLib -> $newLib');
    expect(
      out.skip(1).toList(),
      File(fixture('diff/expected.txt')).readAsLinesSync(),
    );
  });

  test('--json: the envelope, command liberty-diff, completed', () async {
    final code = await run(<String>[
      kLibertyDiffCommand,
      oldLib,
      newLib,
      '--json',
    ]);
    expect(code, 0);
    final doc = document();
    expect(doc.keys, <String>[
      'schema_version',
      'tool',
      'command',
      'outcome',
      'engines',
      'design',
      'body',
      'diagnostics',
    ]);
    expect(doc['command'], 'liberty-diff');
    expect(doc['outcome'], 'completed');
    final body = doc['body']! as Map<String, Object?>;
    expect(body['total'], 7);
    expect(body['changed'], isTrue);
    final changes =
        ((body['pairs']! as List<Object?>).single!
                as Map<String, Object?>)['changes']!
            as List<Object?>;
    expect(
      changes.cast<Map<String, Object?>>().map((c) => c['kind']),
      <String>[
        'unit',
        'cell_removed',
        'cell_added',
        'pin_added',
        'function',
        'area',
        'leakage',
      ],
    );
    final leakage = changes.last! as Map<String, Object?>;
    expect(leakage['unit'], 'W');
    expect(leakage['relative_change'], closeTo(0.25, 1e-12));
    expect(
      (leakage['old_location']! as Map<String, Object?>)['file'],
      oldLib,
    );
  });

  test('--fail-on-change: a change is failed_gate, exit 1', () async {
    final code = await run(<String>[
      kLibertyDiffCommand,
      oldLib,
      newLib,
      '--json',
      '--fail-on-change',
    ]);
    expect(code, 1);
    final doc = document();
    expect(doc['outcome'], 'failed_gate');
    expect(
      (doc['diagnostics']! as List<Object?>).cast<Map<String, Object?>>().map(
        (d) => d['code'],
      ),
      <String>['liberty_diff.changed'],
    );
  });

  test('--fail-on-change on identical files: completed, exit 0', () async {
    final code = await run(<String>[
      kLibertyDiffCommand,
      fixture('diff/dir_old/cells.lib'),
      fixture('diff/dir_new/cells.lib'),
      '--fail-on-change',
    ]);
    expect(code, 0);
    expect(out.last, 'no changes');
  });

  test('directories: the unpaired file is reported and is a change', () async {
    final code = await run(<String>[
      kLibertyDiffCommand,
      fixture('diff/dir_old'),
      fixture('diff/dir_new'),
      '--fail-on-change',
    ]);
    expect(code, 1);
    expect(out, contains('extra.lib: only in the old directory'));
    expect(out.last, '1 change');
  });

  test('an unreadable file is input_error, exit 65', () async {
    final code = await run(<String>[
      kLibertyDiffCommand,
      fixture('broken.lib'),
      oldLib,
      '--json',
    ]);
    expect(code, 65);
    expect(document()['outcome'], 'input_error');
  });

  test(
    'two directories with Liberty files only in subdirectories: input_error, '
    'exit 65, never "no changes"',
    () async {
      // A PDK release keeps its files in subdirectories; comparing the
      // release directories must not pass a gate having compared nothing.
      final tmp = Directory.systemTemp.createTempSync('liberty_diff_nested_');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final oldDir = Directory('${tmp.path}/old/lib')
        ..createSync(recursive: true);
      final newDir = Directory('${tmp.path}/new/lib')
        ..createSync(recursive: true);
      File(oldLib).copySync('${oldDir.path}/a.lib');
      File(newLib).copySync('${newDir.path}/a.lib');
      final code = await run(<String>[
        kLibertyDiffCommand,
        '${tmp.path}/old',
        '${tmp.path}/new',
        '--json',
        '--fail-on-change',
      ]);
      expect(code, 65);
      final doc = document();
      expect(doc['outcome'], 'input_error');
      expect(jsonEncode(doc['diagnostics']), contains('no Liberty file'));
      // The directories that hold the files compare as usual.
      out.clear();
      final nested = await run(<String>[
        kLibertyDiffCommand,
        oldDir.path,
        newDir.path,
        '--json',
      ]);
      expect(nested, 0);
      expect((document()['body']! as Map<String, Object?>)['total'], 7);
    },
  );

  test('a usage error is usage_error, exit 64', () async {
    for (final args in <List<String>>[
      <String>[kLibertyDiffCommand, oldLib],
      <String>[kLibertyDiffCommand, oldLib, newLib, '--bogus'],
      <String>[kLibertyDiffCommand, fixture('diff/dir_old'), oldLib],
    ]) {
      out.clear();
      final code = await run(<String>[...args, '--json']);
      expect(code, 64, reason: '$args');
      expect(document()['outcome'], 'usage_error');
    }
  });

  test('--help prints the usage and exits 0', () async {
    final code = await run(<String>[kLibertyDiffCommand, '--help']);
    expect(code, 0);
    expect(out.join('\n'), contains('Usage: lintcrux liberty-diff'));
    expect(out.join('\n'), contains('--fail-on-change'));
  });
}
