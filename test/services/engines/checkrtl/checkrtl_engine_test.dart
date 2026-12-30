// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The checkrtl engine with Yosys replaced by a stub that replays what the
// real plugin wrote (test/fixtures/checkrtl/, recorded by
// tool/record_checkrtl_fixtures.sh): the command line, the completion rule
// and every way a run can fail.

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:path/path.dart' as p;

final String _fixtures = p.absolute('test', 'fixtures', 'checkrtl');

String _fixture(String name) =>
    File(p.join(_fixtures, name)).readAsStringSync();

/// One scripted Yosys answer.
class _Answer {
  const _Answer({
    this.exitCode = 0,
    this.stderr = '',
    this.reportJson,
    this.log = '',
    this.termination = ProcessTermination.exited,
  });

  final int exitCode;
  final String stderr;

  /// Written to the `-json` path of the script; nothing is written when null.
  final String? reportJson;

  /// Written to the `-l` log path.
  final String log;
  final ProcessTermination termination;
}

class _StubYosys implements ProcessRunner {
  _StubYosys(this.answers, {this.hasSlang = false});

  /// Answers in order; the last one repeats.
  final List<_Answer> answers;
  final bool hasSlang;

  final List<List<String>> calls = <List<String>>[];
  final List<String?> workingDirectories = <String?>[];
  final List<String> slangCommandFiles = <String>[];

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
    if (arguments.contains('help read_slang')) {
      return ProcessRunResult(
        exitCode: 0,
        stdout: hasSlang ? '    read_slang [options] [filenames]\n' : '',
        stderr: '',
      );
    }
    final answer = answers[calls.length.clamp(0, answers.length - 1)];
    calls.add(<String>[executable, ...arguments]);
    workingDirectories.add(workingDirectory);
    final script = arguments[arguments.indexOf('-p') + 1];
    final slang = RegExp('read_slang -f ([^;]+);').firstMatch(script);
    if (slang != null) {
      slangCommandFiles.add(File(slang.group(1)!).readAsStringSync());
    }
    final log = arguments[arguments.indexOf('-l') + 1];
    File(log).writeAsStringSync(answer.log);
    final report = RegExp(r'-json (\S+)').firstMatch(script)!.group(1)!;
    if (answer.reportJson != null) {
      File(report).writeAsStringSync(answer.reportJson!);
    }
    return ProcessRunResult(
      exitCode: answer.exitCode,
      stdout: '',
      stderr: answer.stderr,
      termination: answer.termination,
    );
  }
}

class _MissingYosys implements ProcessRunner {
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
    throw ProcessException(executable, arguments, 'No such file or directory');
  }
}

/// The real two-flop run, replayed.
_Answer get _twoFlop => _Answer(
  reportJson: _fixture('cdc_two_flop.json'),
  log: _fixture('cdc_two_flop.yosys-log.txt'),
  stderr: _fixture('cdc_two_flop.stderr'),
);

late Directory _scratch;
late String _plugin;

LintRunRequest _request({
  List<String> sources = const <String>['cdc_two_flop.v'],
  HdlLanguage language = HdlLanguage.verilog,
  Map<String, Object?> options = const <String, Object?>{},
  EngineBinaryConfig? plugin,
  String? top = 'cdc_two_flop',
  List<String> dropped = const <String>[],
  Map<String, String> parameters = const <String, String>{},
}) => LintRunRequest(
  sourceFiles: <String>[for (final s in sources) p.join(_fixtures, s)],
  binary:
      plugin ??
      EngineBinaryConfig(source: EngineBinarySource.custom, path: _plugin),
  hostBinary: const EngineBinaryConfig(
    source: EngineBinarySource.custom,
    path: '/opt/yosys/bin/yosys',
  ),
  language: language,
  topModule: top,
  options: options,
  projectRoot: _fixtures,
  droppedSources: dropped,
  includePaths: const <String>['/inc'],
  defines: const <String, String>{'WIDTH': '8'},
  parameters: parameters,
);

CheckrtlEngine _engine(ProcessRunner runner, {CheckrtlArgumentHook? hook}) =>
    CheckrtlEngine(
      processRunner: runner,
      tempDirectory: _scratch,
      argumentHook: hook,
    );

String _scriptOf(List<String> call) => call[call.indexOf('-p') + 1];

void main() {
  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    _scratch = Directory.systemTemp.createTempSync('checkrtl_engine_test_');
    _plugin = p.join(_scratch.path, 'checkrtl.so');
    File(_plugin).writeAsStringSync('not a real plugin');
  });
  tearDown(() => _scratch.deleteSync(recursive: true));

  test('identity and capabilities', () {
    final engine = CheckrtlEngine();
    expect(engine.id, 'checkrtl');
    expect(engine.capabilities.pluginOf, 'yosys');
    expect(engine.capabilities.cacheable, isFalse);
    expect(engine.capabilities.elaboratesWithYosys, isTrue);
    expect(engine.capabilities.supportedLanguages, <HdlLanguage>{
      HdlLanguage.verilog,
      HdlLanguage.systemVerilog,
    });
  });

  group('the command line', () {
    test('loads the plugin into the configured Yosys and runs the clock '
        'rules with -all on the read design', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      final out = await _engine(yosys).run(_request()).toList();
      expect(out.where((v) => v.ruleId == 'checkrtl/cdc'), hasLength(1));

      final call = yosys.calls.single;
      expect(call.first, '/opt/yosys/bin/yosys');
      expect(call.sublist(1, 4), <String>['-q', '-m', _plugin]);
      expect(call[4], '-l');
      expect(yosys.workingDirectories.single, _fixtures);
      final script = _scriptOf(call);
      final statements = script.split('; ');
      expect(
        statements[0],
        'read_verilog -I /inc -D WIDTH=8 "${p.join(_fixtures, 'cdc_two_flop.v')}"',
      );
      expect(statements[1], 'hierarchy -check -top cdc_two_flop');
      expect(statements[2], 'checkrtl_models');
      expect(
        statements[3],
        matches(
          RegExp(
            r'^checkrtl -rule clocks -all -max-violations 0 -json \S+report\.json$',
          ),
        ),
      );
      expect(statements, hasLength(4), reason: 'no proc, no synth, no opt');
    });

    test('perEngineOptions.checkrtl.rules adds groups and single rules', () {
      final script = CheckrtlEngine.buildScript(
        _request(),
        reportPath: '/tmp/r.json',
        extraRules: const <String>['structure', 'xctrl'],
        hookArguments: const <String>['-sdc', '/c/top.sdc'],
      );
      expect(
        script,
        endsWith(
          'checkrtl -rule clocks -rule structure -rule xctrl -all '
          '-max-violations 0 -sdc /c/top.sdc -json /tmp/r.json',
        ),
      );
    });

    test('the argument hook reaches checkrtl before -json', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await _engine(
        yosys,
        hook: (_) => const <String>['-testmode', 'scan_en=1'],
      ).run(_request()).toList();
      expect(
        _scriptOf(yosys.calls.single),
        contains('-max-violations 0 -testmode scan_en=1 -json '),
      );
    });

    test(
      'a hook argument a script cannot carry fails before Yosys starts',
      () async {
        final yosys = _StubYosys(<_Answer>[_twoFlop]);
        await expectLater(
          _engine(
            yosys,
            hook: (_) => const <String>['-sdc', 'a b.sdc'],
          ).run(_request()).toList(),
          throwsA(isA<EngineRunFailedException>()),
        );
        expect(yosys.calls, isEmpty);
      },
    );

    test('an unknown rule in the option is an analysis failure', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      final out = await _engine(yosys)
          .run(
            _request(
              options: const <String, Object?>{
                'rules': <String>['dtf'],
              },
            ),
          )
          .toList();
      expect(out.single.ruleId, 'checkrtl/bad-option');
      expect(out.single.raw[Violation.analysisFailedKey], isTrue);
      expect(yosys.calls, isEmpty);
    });

    test(
      'SystemVerilog goes through yosys-slang with the CDC reader options',
      () async {
        final yosys = _StubYosys(<_Answer>[
          _Answer(
            reportJson: _fixture('pkg_cdc_slang.json'),
            log: _fixture('cdc_two_flop.yosys-log.txt'),
          ),
        ], hasSlang: true);
        final out = await _engine(yosys)
            .run(
              _request(
                sources: const <String>['pkg_cdc.sv'],
                language: HdlLanguage.systemVerilog,
                top: 'pkg_cdc',
                parameters: const <String, String>{'W': '4'},
              ),
            )
            .toList();
        final script = _scriptOf(yosys.calls.single);
        expect(script, startsWith('read_slang -f '));
        // yosys-slang applies the parameters itself.
        expect(script, contains('hierarchy -check -top pkg_cdc; '));
        expect(script, isNot(contains('-chparam')));
        final file = yosys.slangCommandFiles.single;
        expect(file, contains('--ignore-initial\n--ignore-assertions\n'));
        expect(file, contains('-G W=4\n'));
        expect(file, contains('"${p.join(_fixtures, 'pkg_cdc.sv')}"'));
        expect(
          out.last.message,
          contains('SystemVerilog was read with yosys-slang'),
        );
      },
    );

    test('parameters go to hierarchy -chparam with the built-in reader', () {
      final script = CheckrtlEngine.buildScript(
        _request(parameters: const <String, String>{'DEPTH': '16'}),
        reportPath: '/tmp/r.json',
      );
      expect(
        script,
        contains('hierarchy -check -top cdc_two_flop -chparam DEPTH 16;'),
      );
    });

    test('with no top module, hierarchy picks it', () {
      final script = CheckrtlEngine.buildScript(
        _request(top: null),
        reportPath: '/tmp/r.json',
      );
      expect(script, contains('hierarchy -check -auto-top;'));
    });
  });

  group('a complete run', () {
    test('every finding, then a summary note', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(
          reportJson: _fixture('clocks_mix.json'),
          log: _fixture('cdc_two_flop.yosys-log.txt'),
        ),
      ]);
      final out = await _engine(yosys)
          .run(
            _request(
              sources: const <String>['clocks_mix.v'],
              top: 'clocks_mix',
            ),
          )
          .toList();
      expect(out, hasLength(8));
      final summary = out.last;
      expect(summary.ruleId, 'checkrtl/summary');
      expect(summary.severity, Severity.note);
      expect(summary.message, contains('over 2 clock domain(s)'));
      expect(summary.message, contains('found 7 finding(s)'));
    });
  });

  group('failures are never clean', () {
    test('no plugin configured: unavailable, Yosys never started', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await expectLater(
        _engine(
          yosys,
        ).run(_request(plugin: const EngineBinaryConfig.system())).toList(),
        throwsA(
          isA<EngineNotAvailableException>().having(
            (e) => e.reason,
            'reason',
            contains('--checkrtl-plugin'),
          ),
        ),
      );
      expect(yosys.calls, isEmpty);
    });

    test('a configured plugin file that does not exist: unavailable', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await expectLater(
        _engine(yosys)
            .run(
              _request(
                plugin: const EngineBinaryConfig(
                  source: EngineBinarySource.custom,
                  path: '/nowhere/checkrtl.so',
                ),
              ),
            )
            .toList(),
        throwsA(
          isA<EngineNotAvailableException>().having(
            (e) => e.resolvedPath,
            'resolvedPath',
            '/nowhere/checkrtl.so',
          ),
        ),
      );
      expect(yosys.calls, isEmpty);
    });

    test('no Yosys: unavailable', () async {
      await expectLater(
        _engine(_MissingYosys()).run(_request()).toList(),
        throwsA(isA<EngineNotAvailableException>()),
      );
    });

    test('a plugin built for another Yosys shows its own text', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(exitCode: 1, stderr: _fixture('version_mismatch.stderr')),
      ]);
      await expectLater(
        _engine(yosys).run(_request()).toList(),
        throwsA(
          isA<EngineRunFailedException>()
              .having((e) => e.exitCode, 'exitCode', 1)
              .having(
                (e) => e.reason,
                'reason',
                allOf(
                  startsWith(
                    'checkrtl_models: this plugin was built for '
                    'another yosys',
                  ),
                  contains('built for: Yosys 0.72+19'),
                  contains('running:   Yosys 0.72+141'),
                  contains('Rebuild the plugin'),
                ),
              ),
        ),
      );
    });

    test('a cancelled run reports nothing, never a clean summary', () async {
      final yosys = _StubYosys(<_Answer>[
        const _Answer(termination: ProcessTermination.cancelled),
      ]);
      final out = await _engine(yosys).run(_request()).toList();
      expect(out, isEmpty);
    });

    test('a reader error is one analysis failure, not findings', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(exitCode: 1, stderr: _fixture('syntax_error.stderr')),
      ]);
      final out = await _engine(yosys)
          .run(
            _request(
              sources: const <String>['syntax_error.v'],
              top: 'syntax_error',
            ),
          )
          .toList();
      expect(out, hasLength(1));
      expect(out.single.ruleId, 'checkrtl/elaboration-failed');
      expect(out.single.raw[Violation.analysisFailedKey], isTrue);
      expect(
        out.single.message,
        contains('syntax error, unexpected TOK_ENDMODULE'),
      );
    });

    test(
      'a crash (exit 139) fails the run and is told apart by the probe',
      () async {
        // The run crashes; the two-flop probe after it runs clean.
        final yosys = _StubYosys(<_Answer>[
          const _Answer(exitCode: 139),
          _twoFlop,
        ]);
        await expectLater(
          _engine(yosys).run(_request()).toList(),
          throwsA(
            isA<EngineRunFailedException>().having(
              (e) => e.reason,
              'reason',
              allOf(
                contains('crashed (exit 139)'),
                contains('the crash is on this design'),
              ),
            ),
          ),
        );
        expect(yosys.calls, hasLength(2));
        expect(_scriptOf(yosys.calls[1]), contains('checkrtl -rule cdc'));
      },
    );

    test(
      'a crash the probe repeats says the plugin does not run here',
      () async {
        final yosys = _StubYosys(<_Answer>[const _Answer(exitCode: -11)]);
        await expectLater(
          _engine(yosys).run(_request()).toList(),
          throwsA(
            isA<EngineRunFailedException>().having(
              (e) => e.reason,
              'reason',
              contains('does not run on a two-flop design in this Yosys'),
            ),
          ),
        );
      },
    );

    test('exit 0 without the end-of-report line', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(
          reportJson: _fixture('cdc_two_flop.json'),
          log: 'Checking module cdc_two_flop\n',
        ),
      ]);
      await expectLater(
        _engine(yosys).run(_request()).toList(),
        throwsA(
          isA<EngineRunFailedException>().having(
            (e) => e.reason,
            'reason',
            contains('did not finish its report'),
          ),
        ),
      );
    });

    test('exit 0 with the marker but no JSON report', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(log: _fixture('cdc_two_flop.yosys-log.txt')),
      ]);
      await expectLater(
        _engine(yosys).run(_request()).toList(),
        throwsA(
          isA<EngineRunFailedException>().having(
            (e) => e.reason,
            'reason',
            contains('wrote no JSON report'),
          ),
        ),
      );
    });

    test('exit 0 with an unreadable JSON report', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(
          reportJson: '{"rules": [',
          log: _fixture('cdc_two_flop.yosys-log.txt'),
        ),
      ]);
      await expectLater(
        _engine(yosys).run(_request()).toList(),
        throwsA(isA<EngineRunFailedException>()),
      );
    });

    test('VHDL in the design: nothing runs', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      final out = await _engine(
        yosys,
      ).run(_request(dropped: const <String>['/p/a.vhd'])).toList();
      expect(out.single.ruleId, 'checkrtl/unsupported-sources');
      expect(out.single.raw[Violation.analysisFailedKey], isTrue);
      expect(yosys.calls, isEmpty);
    });

    test('the scratch directory is removed after the run', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await _engine(yosys).run(_request()).toList();
      expect(
        _scratch.listSync().whereType<Directory>().where(
          (d) => p.basename(d.path).startsWith('lintcrux_checkrtl_'),
        ),
        isEmpty,
      );
    });
  });

  group('probe', () {
    test('passes on a complete run that reports the crossing', () async {
      final engine = _engine(_StubYosys(<_Answer>[_twoFlop]));
      final result = await engine.probe(
        plugin: _plugin,
        yosysBinary: const EngineBinaryConfig.system(),
      );
      expect(result.ok, isTrue);
      expect(result.yosysVersion, startsWith('Yosys 0.72+19'));
    });

    test('fails with the version guard text', () async {
      final engine = _engine(
        _StubYosys(<_Answer>[
          _Answer(exitCode: 1, stderr: _fixture('version_mismatch.stderr')),
        ]),
      );
      final result = await engine.probe(
        plugin: _plugin,
        yosysBinary: const EngineBinaryConfig.system(),
      );
      expect(result.ok, isFalse);
      expect(result.failure, contains('built for another yosys'));
    });

    test('detectVersion names the Yosys the plugin ran in', () async {
      final engine = _engine(_StubYosys(<_Answer>[_twoFlop]));
      final version = await engine.detectVersion(
        EngineBinaryConfig(source: EngineBinarySource.custom, path: _plugin),
      );
      expect(version, startsWith('checkrtl in Yosys 0.72+19'));
      expect(
        await engine.detectVersion(const EngineBinaryConfig.system()),
        isNull,
      );
    });
  });
}
