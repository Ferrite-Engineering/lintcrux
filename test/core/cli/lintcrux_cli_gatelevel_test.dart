// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_exit_codes.dart';
import 'package:lintcrux/core/cli/lintcrux_cli.dart';
import 'package:path/path.dart' as p;

import '../../services/engines/gatelevel/gate_level_fixture_support.dart';

/// The gate-level checks through the command line: a netlist with
/// `--liberty`, `--dont-use-list`, `--supply-net` and `--tie-cell`, as the
/// README's run.
void main() {
  late List<String> out;
  late List<String> err;
  final yosys = _yosysOnPath() ? false : 'yosys not on PATH';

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

  String fixture(String name) => p.absolute(gateLevelFixture(name));

  test('the README run gives the README set', () async {
    final code = await run(<String>[
      fixture('top.v'),
      '--top',
      'top',
      '--engine',
      'gatelevel',
      '--liberty',
      fixture('cells.lib'),
      '--dont-use-list',
      fixture('exclude.cells'),
      '--supply-net',
      'VCCIO',
      '--tie-cell',
      'TIEBUF',
      '--json',
    ]);
    expect(code, CliExitCode.clean, reason: err.join('\n'));
    final body = document()['body']! as Map<String, Object?>;
    final findings = (body['findings']! as List<Object?>)
        .cast<Map<String, Object?>>();
    String describe(Map<String, Object?> f) {
      final raw = f['raw']! as Map<String, Object?>;
      final location = f['location']! as Map<String, Object?>;
      final rule = (f['ruleId']! as String).substring('gatelevel/'.length);
      return '$rule ${raw['instance']} ${raw['pin'] ?? '-'} ${location['line']}';
    }

    final got = <String>{for (final f in findings) describe(f)};
    expect(got, kTopExpected);
  }, skip: yosys);

  test('a missing --dont-use-list is a usage error', () async {
    final code = await run(<String>[
      fixture('top.v'),
      '--liberty',
      fixture('cells.lib'),
      '--dont-use-list',
      fixture('no_such.cells'),
    ]);
    expect(code, CliExitCode.usage);
    expect(err.join('\n'), contains('Cell list not found'));
  });

  test(
    '--engine gatelevel without Liberty files says why it was skipped',
    () async {
      final code = await run(<String>[
        fixture('top.v'),
        '--top',
        'top',
        '--engine',
        'gatelevel',
      ]);
      expect(code, isNot(CliExitCode.clean));
      expect(err.join('\n'), contains('names no Liberty file'));
    },
  );
}

bool _yosysOnPath() {
  final pathVar = Platform.environment['PATH'] ?? '';
  final exe = Platform.isWindows ? 'yosys.exe' : 'yosys';
  for (final d in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (d.isEmpty) continue;
    if (File('$d${Platform.pathSeparator}$exe').existsSync()) return true;
  }
  return false;
}
