// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// `lintcrux baseline set|clear`: the free CLI writes the baseline file its
// own `--fail-on-new-violations` gate reads, with no licence anywhere.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_exit_codes.dart';
import 'package:lintcrux/core/cli/lintcrux_cli.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/baseline_violation.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/engine_registry.dart';
import 'package:lintcrux/services/headless/cli_baseline_reader.dart';
import 'package:path/path.dart' as p;

/// Reports two findings in `top.sv`, or fails when [fail] is set.
class _FindingEngine implements LintEngine {
  _FindingEngine({this.fail = false});

  final bool fail;

  @override
  String get id => 'finding';
  @override
  String get displayName => 'Finding';
  @override
  EngineCapabilities get capabilities => const EngineCapabilities(
    supportedLanguages: {HdlLanguage.systemVerilog, HdlLanguage.verilog},
  );
  @override
  Future<String?> detectVersion(EngineBinaryConfig config) async => '1.0.0';
  @override
  Stream<Violation> run(LintRunRequest request) async* {
    if (fail) {
      throw const EngineRunFailedException(
        engineId: 'finding',
        exitCode: 2,
        reason: 'exited 2 without reporting a finding',
      );
    }
    final file = request.sourceFiles.single;
    yield Violation(
      engineId: id,
      ruleId: 'finding/unused',
      severity: Severity.warning,
      message: 'signal `a` is never read',
      location: SourceLocation(file: file, line: 3, column: 5),
    );
    yield Violation(
      engineId: id,
      ruleId: 'finding/width',
      severity: Severity.error,
      message: 'width mismatch: 8 bits into 4',
      location: SourceLocation(file: file, line: 7, column: 1),
    );
  }

  @override
  Stream<Violation> runIncremental(
    LintRunRequest request,
    Set<String> changedFiles,
  ) => run(request);
  @override
  void cancel() {}
}

void main() {
  late Directory tmp;
  late List<String> out;
  late List<String> err;
  late String projectPath;
  late String baselinePath;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('lintcrux_cli_baseline_');
    out = <String>[];
    err = <String>[];
    File(
      p.join(tmp.path, 'top.sv'),
    ).writeAsStringSync('module top;\nendmodule\n');
    projectPath = p.join(tmp.path, 'p.lintcrux');
    File(projectPath).writeAsStringSync('''
{"version":1,"name":"p","rootPath":".","sourceFiles":["top.sv"],
 "language":"systemverilog","enabledEngineIds":["finding"]}
''');
    baselinePath = p.join(tmp.path, CliBaselineReader.defaultFileName);
  });
  tearDown(() {
    if (tmp.existsSync()) tmp.deleteSync(recursive: true);
  });

  // `installSignalReaper: false`: the reaper attaches process-wide handlers.
  // No licence, no policy file, no decorator: the plain open-core binary.
  LintcruxCli cli({bool fail = false}) => LintcruxCli(
    registry: EngineRegistry(<LintEngine>[_FindingEngine(fail: fail)]),
    installSignalReaper: false,
  );

  Future<int> run(List<String> args, {bool fail = false}) =>
      cli(fail: fail).run(args, stdoutSink: out.add, stderrSink: err.add);

  group('baseline set', () {
    test(
      'writes a file the gate reads back with the same fingerprints',
      () async {
        expect(
          await run(<String>['baseline', 'set', projectPath]),
          CliExitCode.clean,
        );
        expect(
          out.last,
          'lintcrux: froze 2 violation(s) into '
          '${p.normalize(baselinePath)}',
        );

        final read = await const CliBaselineReader().read(baselinePath);
        expect(read.isCorrupt, isFalse);
        expect(read.hasBaseline, isTrue);
        // The fingerprint is (rule, project-relative file, message), computed
        // here from the two findings the engine reports, not from the file.
        expect(
          read.baseline!.frozenViolations.map((v) => v.fingerprint).toSet(),
          <String>{
            BaselineFingerprint.compute(
              ruleId: 'finding/unused',
              filePath: 'top.sv',
              message: 'signal `a` is never read',
            ),
            BaselineFingerprint.compute(
              ruleId: 'finding/width',
              filePath: 'top.sv',
              message: 'width mismatch: 8 bits into 4',
            ),
          },
        );

        out.clear();
        err.clear();
        expect(
          await run(<String>[projectPath, '--fail-on-new-violations']),
          CliExitCode.clean,
        );
      },
    );

    test('the file carries no machine path and no user name', () async {
      expect(
        await run(<String>['baseline', 'set', projectPath]),
        CliExitCode.clean,
      );
      final text = File(baselinePath).readAsStringSync();
      final json = jsonDecode(text) as Map<String, dynamic>;
      expect(json['projectPath'], '.');
      expect(json.containsKey('createdBy'), isFalse);
      final files = (json['frozenViolations'] as List<dynamic>)
          .map((v) => (v as Map<String, dynamic>)['filePath'])
          .toSet();
      expect(files, <Object?>{'top.sv'});
      // Nowhere in the file: not the project, not the temp directory.
      expect(text, isNot(contains(tmp.path)));
      expect(text, isNot(contains(p.basename(tmp.path))));
    });

    test('--author records the name it is given', () async {
      expect(
        await run(<String>[
          'baseline',
          'set',
          '--author',
          'ci-bot',
          projectPath,
        ]),
        CliExitCode.clean,
      );
      final json =
          jsonDecode(File(baselinePath).readAsStringSync())
              as Map<String, dynamic>;
      expect(json['createdBy'], 'ci-bot');
    });

    test('a checkout elsewhere gates identically', () async {
      expect(
        await run(<String>['baseline', 'set', projectPath]),
        CliExitCode.clean,
      );
      final other = Directory.systemTemp.createTempSync('lintcrux_cli_moved_');
      addTearDown(() => other.deleteSync(recursive: true));
      for (final name in <String>[
        'top.sv',
        'p.lintcrux',
        CliBaselineReader.defaultFileName,
      ]) {
        File(p.join(tmp.path, name)).copySync(p.join(other.path, name));
      }
      tmp.deleteSync(recursive: true);
      out.clear();
      err.clear();
      expect(
        await run(<String>[
          p.join(other.path, 'p.lintcrux'),
          '--fail-on-new-violations',
        ]),
        CliExitCode.clean,
      );
      final read = await const CliBaselineReader().read(
        p.join(other.path, CliBaselineReader.defaultFileName),
      );
      expect(
        p.canonicalize(read.baseline!.projectPath),
        p.canonicalize(other.path),
      );
    });

    test(
      'the gate fails without it: the frozen findings are what passed',
      () async {
        expect(
          await run(<String>[projectPath, '--fail-on-new-violations']),
          CliExitCode.newViolations,
        );
      },
    );

    test('--baseline names the file', () async {
      final custom = p.join(tmp.path, 'ci', 'base.json');
      expect(
        await run(<String>[
          'baseline',
          'set',
          '--baseline',
          custom,
          projectPath,
        ]),
        CliExitCode.clean,
      );
      expect(File(custom).existsSync(), isTrue);
      expect(File(baselinePath).existsSync(), isFalse);
      expect(
        await run(<String>[
          projectPath,
          '--fail-on-new-violations',
          '--baseline',
          custom,
        ]),
        CliExitCode.clean,
      );
    });

    test('a run that failed writes nothing and keeps its exit code', () async {
      File(baselinePath).writeAsStringSync('{"keep": "me"}');
      expect(
        await run(<String>['baseline', 'set', projectPath], fail: true),
        CliExitCode.runFailed,
      );
      expect(File(baselinePath).readAsStringSync(), '{"keep": "me"}');
      expect(err.join('\n'), contains('no baseline was written'));
      expect(out.join('\n'), isNot(contains('froze')));
    });

    test('a run that failed writes nothing when there was no file', () async {
      expect(
        await run(<String>['baseline', 'set', projectPath], fail: true),
        CliExitCode.runFailed,
      );
      expect(File(baselinePath).existsSync(), isFalse);
    });

    test('--json is refused: baseline writes no document', () async {
      expect(
        await run(<String>['baseline', 'set', projectPath, '--json']),
        CliExitCode.usage,
      );
      expect(File(baselinePath).existsSync(), isFalse);
    });
  });

  group('baseline clear', () {
    test('deletes the file', () async {
      await run(<String>['baseline', 'set', projectPath]);
      expect(File(baselinePath).existsSync(), isTrue);
      expect(
        await run(<String>['baseline', 'clear', projectPath]),
        CliExitCode.clean,
      );
      expect(File(baselinePath).existsSync(), isFalse);
      expect(out.last, contains('cleared baseline'));
    });

    test('is clean when there is none', () async {
      expect(
        await run(<String>['baseline', 'clear', projectPath]),
        CliExitCode.clean,
      );
    });

    test('an unusable positional is a usage error', () async {
      expect(
        await run(<String>['baseline', 'clear', p.join(tmp.path, 'x.txt')]),
        CliExitCode.usage,
      );
    });
  });

  group('the command line', () {
    test('--help prints the baseline usage', () async {
      expect(await run(<String>['baseline', '--help']), CliExitCode.clean);
      expect(out.single, startsWith('Usage: lintcrux baseline set'));
      expect(LintcruxCli.isHelpOrVersion(<String>['baseline', '-h']), isTrue);
    });

    test('--version prints the version', () async {
      expect(
        await run(<String>['baseline', 'set', '--version']),
        CliExitCode.clean,
      );
      expect(
        LintcruxCli.isHelpOrVersion(<String>['baseline', 'set', '--version']),
        isTrue,
      );
    });

    test('an unknown action is a usage error', () async {
      expect(
        await run(<String>['baseline', 'freeze', projectPath]),
        CliExitCode.usage,
      );
      expect(
        err.first,
        contains('expected "baseline set" or "baseline clear"'),
      );
      expect(
        LintcruxCli.isHelpOrVersion(<String>['baseline', 'freeze']),
        isFalse,
      );
    });

    test('the lint usage names the subcommand', () async {
      await run(<String>['--help']);
      expect(out.join('\n'), contains('lintcrux baseline set|clear'));
      expect(out.join('\n'), isNot(contains('written by LintCrux Pro')));
    });
  });
}
