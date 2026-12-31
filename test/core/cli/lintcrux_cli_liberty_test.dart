// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_exit_codes.dart';
import 'package:lintcrux/core/cli/lintcrux_cli.dart';
import 'package:lintcrux/services/engines/liberty/liberty_checks.dart';
import 'package:path/path.dart' as p;

import '../../services/engines/liberty/liberty_fixture_support.dart';

/// The library check through the command line: `--liberty`, `--liberty-group`
/// and a project's `libertyFiles` / `libertyGroups`, with no design.
void main() {
  late List<String> out;
  late List<String> err;
  late Directory tmp;

  setUp(() {
    out = <String>[];
    err = <String>[];
    tmp = Directory.systemTemp.createTempSync('lintcrux_cli_liberty_');
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  Future<int> run(List<String> args) =>
      LintcruxCli(installSignalReaper: false).run(
        args,
        stdoutSink: out.add,
        stderrSink: err.add,
      );

  Map<String, Object?> document() =>
      jsonDecode(out.join('\n')) as Map<String, Object?>;

  List<Expected> findingsOf(Map<String, Object?> doc) {
    final body = doc['body']! as Map<String, Object?>;
    return <Expected>[
      for (final f
          in (body['findings']! as List<Object?>).cast<Map<String, Object?>>())
        (
          rule: (f['ruleId']! as String).substring('liberty/'.length),
          file: (f['location']! as Map<String, Object?>)['file']! as String,
          line: (f['location']! as Map<String, Object?>)['line']! as int,
        ),
    ];
  }

  test(
    'three --liberty corners with no design: the 16 of the README',
    () async {
      final code = await run(<String>[
        '--liberty',
        fixture('fx_tt.lib'),
        '--liberty',
        fixture('fx_ss.lib'),
        '--liberty',
        fixture('fx_ff.lib'),
        '--json',
      ]);
      final doc = document();
      expect(code, CliExitCode.clean, reason: err.join('\n'));
      expect(doc['outcome'], 'completed');
      expect(sorted(findingsOf(doc)), sorted(threeCornerExpected()));
      final runs =
          ((doc['body']! as Map<String, Object?>)['engine_runs']!
                  as List<Object?>)
              .cast<Map<String, Object?>>();
      expect(runs.map((r) => r['id']), <String>['liberty']);
      // No engine is said to have been skipped for want of sources.
      expect(err.join('\n'), isNot(contains('no compatible source files')));
    },
  );

  test('--exit-code fails the gate on the findings', () async {
    final code = await run(<String>[
      '--liberty',
      fixture('fx_tt.lib'),
      '--exit-code',
    ]);
    expect(code, CliExitCode.violations);
  });

  test('an unreadable Liberty file is a failed run, never clean', () async {
    final code = await run(<String>[
      '--liberty',
      fixture('broken.lib'),
      '--json',
    ]);
    expect(code, CliExitCode.runFailed);
    expect(document()['outcome'], 'engine_error');
  });

  test('a Liberty file that does not exist is a usage error', () async {
    final code = await run(<String>[
      '--liberty',
      p.join(tmp.path, 'nowhere.lib'),
    ]);
    expect(code, CliExitCode.usage);
    expect(err.join('\n'), contains('Liberty file not found'));
  });

  test('--liberty-group keeps the libraries apart', () async {
    final code = await run(<String>[
      '--liberty-group',
      'std=${fixture('groups/std_tt.lib')}',
      '--liberty-group',
      'std=${fixture('groups/std_ss.lib')}',
      '--liberty-group',
      'macro=${fixture('groups/sram.lib')}',
      '--json',
    ]);
    expect(code, CliExitCode.clean, reason: err.join('\n'));
    final sram = fixture('groups/sram.lib');
    expect(findingsOf(document()), <Expected>[
      at(LibertyRules.singleCorner, sram, 'sram-library'),
    ]);
  });

  test('the same three as plain --liberty: one group-mismatch', () async {
    await run(<String>[
      '--liberty',
      fixture('groups/std_tt.lib'),
      '--liberty',
      fixture('groups/std_ss.lib'),
      '--liberty',
      fixture('groups/sram.lib'),
      '--json',
    ]);
    final sram = fixture('groups/sram.lib');
    expect(findingsOf(document()), <Expected>[
      at(LibertyRules.groupMismatch, sram, 'sram-library'),
    ]);
  });

  test('a project with libertyGroups and no sources', () async {
    final project = p.join(tmp.path, 'lib.lintcrux');
    File(project).writeAsStringSync(
      jsonEncode(<String, Object?>{
        'version': 1,
        'name': 'lib',
        'rootPath': '.',
        'libertyGroups': <String, Object?>{
          'std': <String>[
            fixture('groups/std_tt.lib'),
            fixture('groups/std_ss.lib'),
          ],
          'macro': <String>[fixture('groups/sram.lib')],
        },
      }),
    );
    final code = await run(<String>[project, '--json']);
    expect(code, CliExitCode.clean, reason: err.join('\n'));
    final sram = fixture('groups/sram.lib');
    expect(findingsOf(document()), <Expected>[
      at(LibertyRules.singleCorner, sram, 'sram-library'),
    ]);
  });

  test('--engine liberty with no Liberty file is never a clean run', () async {
    final design = p.join(tmp.path, 'top.sv');
    File(design).writeAsStringSync('module top; endmodule\n');
    final code = await run(<String>[design, '--engine', 'liberty', '--json']);
    expect(code, isNot(CliExitCode.clean));
    expect(document()['outcome'], isNot('completed'));
    expect(
      err.join('\n'),
      contains('engine "liberty" was selected but the run names no Liberty'),
    );
  });

  test(
    'a project naming a Liberty file that is missing does not load',
    () async {
      final project = p.join(tmp.path, 'lib.lintcrux');
      File(project).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 1,
          'name': 'lib',
          'rootPath': '.',
          'libertyFiles': <String>['missing.lib'],
        }),
      );
      final code = await run(<String>[project]);
      expect(code, CliExitCode.runFailed);
      expect(err.join('\n'), contains('Liberty file listed in the project'));
    },
  );
}
