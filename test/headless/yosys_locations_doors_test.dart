// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// A Yosys logic loop and latch reach both doors at the RTL lines Yosys gave
// them: the `lint` tool's `content[0]` text is byte for byte what
// `lintcrux <files> --json` writes (contracts rule 3), and `--sarif` cites
// the same lines, all through the real Yosys check engine. Yosys itself is a
// stub that answers with the real stderr of
// `test/fixtures/engines/yosys/generated/loop_and_latch/`; nothing here runs
// a process.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:crux_mcp/crux_mcp.dart' hide HeadlessTelemetry;
import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/lintcrux_cli.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/headless/lint_document.dart';
import 'package:lintcrux/headless/lintcrux_mcp.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/engines/yosys/yosys_check_engine.dart';
import 'package:path/path.dart' as p;

const String _caseDir = 'test/fixtures/engines/yosys/generated/loop_and_latch';

/// Yosys, answering every check run with the case's captured stderr and exit
/// status 1. The capture ran on the bare file name; LintCrux hands Yosys the
/// absolute path, which Yosys writes back into the process name and every
/// `source:` span, so the stub does the same with [rtl].
class _CannedYosys implements ProcessRunner {
  _CannedYosys(this.rtl);

  final String rtl;

  @override
  Future<ProcessRunResult> run(
    String executable,
    List<String> arguments, {
    String? workingDirectory,
    Map<String, String>? environment,
    Duration? timeout,
    Future<void>? cancelSignal,
    String? stdoutFilePath,
    void Function(String line)? onStderrLine,
  }) async {
    if (arguments.length >= 3 && arguments[0] == '-q' && arguments[1] == '-p') {
      final json = RegExp('write_json "([^"]+)"').firstMatch(arguments[2]);
      if (json != null) File(json.group(1)!).writeAsStringSync('{}');
      final stderr = File(
        p.join(_caseDir, 'output.txt'),
      ).readAsStringSync().replaceAll('loop_and_latch.v', rtl);
      return ProcessRunResult(exitCode: 1, stdout: '', stderr: stderr);
    }
    if (arguments.contains('help read_slang')) {
      return const ProcessRunResult(
        exitCode: 0,
        stdout: 'No such command or cell type: read_slang\n',
        stderr: '',
      );
    }
    return const ProcessRunResult(
      exitCode: 0,
      stdout: 'Yosys 0.70+post\n',
      stderr: '',
    );
  }
}

void main() {
  late Directory tmp;
  late String root;
  late String rtl;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    tmp = Directory.systemTemp.createTempSync('lintcrux_yosys_doors_');
    root = p.join(tmp.path, 'root');
    Directory(root).createSync();
    rtl = p.join(root, 'loop_and_latch.v');
    File(p.join(_caseDir, 'loop_and_latch.v')).copySync(rtl);
  });

  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  LintcruxCli cli() => LintcruxCli(
    registry: EngineRegistry(<LintEngine>[
      YosysCheckEngine(processRunner: _CannedYosys(rtl)),
    ]),
    installSignalReaper: false,
    program: const McpProgram(name: 'lintcrux', version: '9.9.9'),
    withheld: openCoreWithheld,
    mcpTelemetry: () => null,
  );

  const arguments = <String, Object?>{
    'files': <String>['loop_and_latch.v'],
    'top': 'loop_and_latch',
    'engines': <String>['yosys'],
  };

  /// The command line the server builds for [arguments], less `--json`.
  List<String> argv() {
    final tool = kLintcruxMcpTools.firstWhere((t) => t.name == kLintCommand);
    final checked = tool.check(arguments, Confinement(root));
    return (checked as McpArguments).argv;
  }

  Future<String> toolText() async {
    final line = await cli()
        .server(root: root)
        .handleLine(
          jsonEncode(<String, Object?>{
            'jsonrpc': '2.0',
            'id': 1,
            'method': 'tools/call',
            'params': <String, Object?>{
              'name': kLintCommand,
              'arguments': arguments,
            },
          }),
        );
    final result =
        (jsonDecode(line!) as Map<String, Object?>)['result']!
            as Map<String, Object?>;
    return ((result['content']! as List<Object?>).first!
            as Map<String, Object?>)['text']!
        as String;
  }

  Future<(String, int)> commandLine(List<String> args) async {
    final out = <String>[];
    final code = await cli().run(
      args,
      stdoutSink: out.add,
      stderrSink: (_) {},
    );
    return (out.isEmpty ? '' : '${out.join('\n')}\n', code);
  }

  test('the tool and --json write the same bytes, at the RTL lines', () async {
    final text = await toolText();
    final (stdoutText, code) = await commandLine(<String>[...argv(), '--json']);
    expect(stdoutText, text);
    expect(code, 0);

    final body =
        (jsonDecode(text) as Map<String, Object?>)['body']!
            as Map<String, Object?>;
    final findings = (body['findings']! as List<Object?>)
        .cast<Map<String, Object?>>();
    Map<String, Object?> finding(String ruleId) =>
        findings.singleWhere((f) => f['ruleId'] == ruleId);
    // Read off loop_and_latch.v: the loop's first cell is `b | n1` (line 13,
    // column 15), the other `a & n2` (line 12, column 15); the latch's
    // process is the `always @*` on line 15.
    final loop = finding('yosys/logic-loop');
    expect(loop['location'], <String, Object?>{
      'file': rtl,
      'line': 13,
      'column': 15,
    });
    expect(loop['relatedLocations'], <Object?>[
      <String, Object?>{'file': rtl, 'line': 12, 'column': 15},
    ]);
    final latch = finding('yosys/latch-inferred');
    expect((latch['location']! as Map<String, Object?>)['file'], rtl);
    expect((latch['location']! as Map<String, Object?>)['line'], 15);
  });

  // The design has one logic loop and one latch, both warnings. The line
  // `ERROR: Found 1 problems in 'check -assert'.` counts them: a note, so no
  // error-severity finding reaches either door and `--exit-code` sees the
  // findings Yosys made on the design, not a second copy of them.
  test('no error-severity finding: the check summary is a note', () async {
    final (text, _) = await commandLine(<String>[...argv(), '--json']);
    final body =
        (jsonDecode(text) as Map<String, Object?>)['body']!
            as Map<String, Object?>;
    final findings = (body['findings']! as List<Object?>)
        .cast<Map<String, Object?>>();
    expect(
      {for (final f in findings) f['ruleId']: f['severity']},
      {
        'yosys/latch-inferred': 'warning',
        'yosys/logic-loop': 'warning',
        'yosys/check-summary': 'note',
      },
    );

    final out = p.join(tmp.path, 'levels.sarif');
    await commandLine(<String>[...argv(), '--sarif', out]);
    final sarif =
        jsonDecode(File(out).readAsStringSync()) as Map<String, Object?>;
    final levels = <Object?>{
      for (final run in sarif['runs']! as List<Object?>)
        for (final r
            in ((run! as Map<String, Object?>)['results']! as List<Object?>)
                .cast<Map<String, Object?>>())
          r['level'],
    };
    expect(levels, isNot(contains('error')));
  });

  test('--sarif cites the same lines', () async {
    final out = p.join(tmp.path, 'out.sarif');
    final (_, code) = await commandLine(<String>[...argv(), '--sarif', out]);
    expect(code, 0);

    final sarif =
        jsonDecode(File(out).readAsStringSync()) as Map<String, Object?>;
    final results = <Map<String, Object?>>[
      for (final run in sarif['runs']! as List<Object?>)
        ...((run! as Map<String, Object?>)['results']! as List<Object?>)
            .cast<Map<String, Object?>>(),
    ];
    Map<String, Object?> result(String ruleId) =>
        results.singleWhere((r) => (r['ruleId']! as String).endsWith(ruleId));
    (String, int, int?) cite(Object? location) {
      final physical =
          (location! as Map<String, Object?>)['physicalLocation']!
              as Map<String, Object?>;
      final uri =
          (physical['artifactLocation']! as Map<String, Object?>)['uri']!
              as String;
      final region = physical['region']! as Map<String, Object?>;
      return (uri, region['startLine']! as int, region['startColumn'] as int?);
    }

    final loop = result('logic-loop');
    expect(
      cite((loop['locations']! as List<Object?>).single),
      ('loop_and_latch.v', 13, 15),
    );
    expect(
      <Object?>[
        for (final l in loop['relatedLocations']! as List<Object?>) cite(l),
      ],
      <Object?>[('loop_and_latch.v', 12, 15)],
    );
    final latch = result('latch-inferred');
    final (uri, line, _) = cite((latch['locations']! as List<Object?>).single);
    expect((uri, line), ('loop_and_latch.v', 15));
  });

  // LintCrux 2.0 had no location for either finding: it filed the loop under
  // `<yosys>` (its message quotes no `\NAME`) and the latch under
  // `<module:loop_and_latch>`, and a 2.0 baseline froze them there. It also
  // knew no rule for the check summary, and named it
  // `yosys/found-problems-in-check` from its words; 2.1 calls it
  // `yosys/check-summary`, and the baseline entry still holds it. Each
  // fingerprint below is FNV-1a 64 over `<rule>|<file>|<message>` (the
  // crux-fnv1a64/1 layout), computed outside this code base from those
  // fields; the messages are the case's, with the project root removed.
  group('a baseline LintCrux 2.0 wrote', () {
    const loopAt20 = <String, Object?>{
      'fingerprint': 'f5e7bb1f43d7557f',
      'ruleId': 'yosys/logic-loop',
      'filePath': '<yosys>',
      'line': 1,
      'message': 'found logic loop in module loop_and_latch:',
    };
    const latchAt20 = <String, Object?>{
      'fingerprint': '0f2d9398bb94498a',
      'ruleId': 'yosys/latch-inferred',
      'filePath': '<module:loop_and_latch>',
      'line': 1,
      'message':
          r"Latch inferred for signal `\loop_and_latch.\q' from process "
          r"`\loop_and_latch.$proc$loop_and_latch.v:15$3': "
          r'$auto$proc_dlatch.cc:559:proc_dlatch$17',
    };
    const summaryAt20 = <String, Object?>{
      'fingerprint': '86d7e2171e0dd437',
      'ruleId': 'yosys/found-problems-in-check',
      'filePath': '<yosys>',
      'line': 1,
      'message': "Found 1 problems in 'check -assert'.",
    };

    String baselineFile(List<Map<String, Object?>> frozen) {
      final path = p.join(tmp.path, 'baseline.json');
      File(path).writeAsStringSync(
        jsonEncode(<String, Object?>{
          'version': 2,
          'baselineId': 'set-by-2.0',
          'createdAt': '2026-12-01T00:00:00.000Z',
          'projectPath': root,
          'frozenViolations': frozen,
        }),
      );
      return path;
    }

    Future<(Map<String, String?>, int)> gate(String baseline) async {
      final (text, code) = await commandLine(<String>[
        ...argv(),
        '--baseline',
        baseline,
        '--fail-on-new-violations',
        '--json',
      ]);
      final body =
          (jsonDecode(text) as Map<String, Object?>)['body']!
              as Map<String, Object?>;
      return (
        <String, String?>{
          for (final f
              in (body['findings']! as List<Object?>)
                  .cast<Map<String, Object?>>())
            f['ruleId']! as String: f['baseline'] as String?,
        },
        code,
      );
    }

    test('still holds the loop and the latch at their RTL lines', () async {
      final (states, code) = await gate(
        baselineFile(<Map<String, Object?>>[loopAt20, latchAt20, summaryAt20]),
      );
      expect(states, <String, String?>{
        'yosys/latch-inferred': 'existing',
        'yosys/logic-loop': 'existing',
        'yosys/check-summary': 'existing',
      });
      expect(code, 0);
    });

    test(
      'without the loop entry, the loop is new and the gate fails',
      () async {
        final (states, code) = await gate(
          baselineFile(<Map<String, Object?>>[latchAt20, summaryAt20]),
        );
        expect(states['yosys/logic-loop'], 'new');
        expect(states['yosys/latch-inferred'], 'existing');
        expect(code, 2);
      },
    );
  });
}
