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
import 'package:lintcrux/domain/interfaces/checkrtl_run_extension.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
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

  /// The text of the `-waivers` file of every run, read while Yosys "runs".
  final List<String> waiverFiles = <String>[];

  /// The `-json` argument of every run, as the script names it.
  final List<String> reportArguments = <String>[];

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
    // A relative path in the script is resolved where Yosys runs, as
    // checkrtl and read_slang resolve it.
    String resolve(String path) =>
        p.isAbsolute(path) || workingDirectory == null
        ? path
        : p.join(workingDirectory, path);
    final slang = RegExp('read_slang -f ([^;]+);').firstMatch(script);
    if (slang != null) {
      slangCommandFiles.add(
        File(resolve(slang.group(1)!)).readAsStringSync(),
      );
    }
    final waivers = RegExp(r'-waivers (\S+)').firstMatch(script);
    if (waivers != null) {
      waiverFiles.add(File(resolve(waivers.group(1)!)).readAsStringSync());
    }
    final log = arguments[arguments.indexOf('-l') + 1];
    File(log).writeAsStringSync(answer.log);
    final report = RegExp(r'-json (\S+)').firstMatch(script)!.group(1)!;
    reportArguments.add(report);
    if (answer.reportJson != null) {
      File(resolve(report)).writeAsStringSync(answer.reportJson!);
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

CheckrtlEngine _engine(
  ProcessRunner runner, {
  CheckrtlArgumentHook? hook,
  CheckrtlRunExtension? extension,
}) => CheckrtlEngine(
  processRunner: runner,
  tempDirectory: _scratch,
  argumentHook: hook,
  runExtension: extension,
);

/// A [CheckrtlRunExtension] that answers every run with [inputs] and counts
/// the runs it was asked about.
class _FixedExtension implements CheckrtlRunExtension {
  _FixedExtension(this.inputs);

  final CheckrtlRunInputs inputs;
  int prepared = 0;

  @override
  CheckrtlRunInputs prepare(LintRunRequest request) {
    prepared++;
    return inputs;
  }
}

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

    test('by default the held test pins reach checkrtl as -testmode, an SDC '
        'set_case_analysis beneath the project', () async {
      final sdc = File(p.join(_scratch.path, 'held.sdc'))
        ..writeAsStringSync(
          'set_case_analysis 1 [get_ports scan_en]\n'
          'set_case_analysis 1 [get_ports test_mode]\n'
          // Not a plain port name: holds nothing.
          'set_case_analysis 0 [get_ports {dbg*}]\n',
        );
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await CheckrtlEngine(processRunner: yosys, tempDirectory: _scratch)
          .run(
            _request().copyWith(
              testModePins: const <String, int>{'test_mode': 0},
              constraintFiles: <String>[sdc.path],
            ),
          )
          .toList();
      expect(
        _scriptOf(yosys.calls.single),
        contains(
          '-max-violations 0 -sdc ${sdc.path} -testmode scan_en=1 '
          '-testmode test_mode=0 -json ',
        ),
      );
    });

    test('the project SDC files reach checkrtl as -sdc, XDC and pin files '
        'do not', () async {
      final request = LintRunRequest(
        sourceFiles: <String>[p.join(_fixtures, 'cdc_two_flop.v')],
        binary: EngineBinaryConfig(
          source: EngineBinarySource.custom,
          path: _plugin,
        ),
        hostBinary: const EngineBinaryConfig(
          source: EngineBinarySource.custom,
          path: '/opt/yosys/bin/yosys',
        ),
        language: HdlLanguage.verilog,
        topModule: 'cdc_two_flop',
        projectRoot: _fixtures,
        constraintFiles: <String>[
          p.join(_fixtures, 'ghost_clock.sdc'),
          p.join(_fixtures, 'board.xdc'),
          p.join(_fixtures, 'pins.pcf'),
          p.join(_fixtures, 'more.SDC'),
        ],
      );
      expect(CheckrtlEngine.projectSdcArguments(request), <String>[
        '-sdc',
        p.join(_fixtures, 'ghost_clock.sdc'),
        '-sdc',
        p.join(_fixtures, 'more.SDC'),
      ]);
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await _engine(
        yosys,
        hook: CheckrtlEngine.projectSdcArguments,
      ).run(request).toList();
      expect(
        _scriptOf(yosys.calls.single),
        contains(
          '-max-violations 0 -sdc ${p.join(_fixtures, 'ghost_clock.sdc')} '
          '-sdc ${p.join(_fixtures, 'more.SDC')} -json ',
        ),
      );
    });

    test('by default, with no held test pin, no -testmode', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      await CheckrtlEngine(
        processRunner: yosys,
        tempDirectory: _scratch,
      ).run(_request()).toList();
      expect(_scriptOf(yosys.calls.single), isNot(contains('-testmode')));
    });

    test('the default registry installs the default hook', () {
      final engine = defaultEngineRegistry().get('checkrtl')! as CheckrtlEngine;
      expect(engine.argumentHook, same(CheckrtlEngine.defaultArguments));
    });

    test('an SDC path with a space is named relative to the project', () {
      final root = p.join(_scratch.path, 'First Last', 'proj');
      expect(
        CheckrtlEngine.projectSdcArguments(
          LintRunRequest(
            sourceFiles: <String>[p.join(root, 'top.v')],
            binary: const EngineBinaryConfig.system(),
            language: HdlLanguage.verilog,
            projectRoot: root,
            constraintFiles: <String>[p.join(root, 'timing', 'top.sdc')],
          ),
        ),
        <String>['-sdc', p.join('timing', 'top.sdc')],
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

    group('the run extension', () {
      const waivers =
          '{"waivers": [\n'
          '  {"rule": "cdc", "reason": "r"}\n'
          ']}\n';

      test('its file is written in the scratch directory and named with its '
          'option, after the hook arguments and before -json', () async {
        final yosys = _StubYosys(<_Answer>[_twoFlop]);
        final extension = _FixedExtension(
          const CheckrtlRunInputs(
            arguments: <String>['-cdc-attr', 'ASYNC_REG'],
            files: <CheckrtlGeneratedFile>[
              CheckrtlGeneratedFile(
                option: '-waivers',
                name: 'cdc-waivers.json',
                contents: waivers,
              ),
            ],
          ),
        );
        await _engine(
          yosys,
          hook: (_) => const <String>['-testmode', 'scan_en=1'],
          extension: extension,
        ).run(_request()).toList();
        expect(extension.prepared, 1);
        final script = _scriptOf(yosys.calls.single);
        expect(
          script,
          matches(
            RegExp(
              '-max-violations 0 -testmode scan_en=1 -cdc-attr ASYNC_REG '
              r'-waivers \S+cdc-waivers\.json -json \S+report\.json$',
            ),
          ),
        );
        expect(yosys.waiverFiles, <String>[waivers]);
        expect(
          _scratch.listSync().whereType<Directory>(),
          isEmpty,
          reason: 'the run scratch directory, file included, is removed',
        );
      });

      test('its notes are reported, before the findings', () async {
        final yosys = _StubYosys(<_Answer>[_twoFlop]);
        const note = Violation(
          engineId: 'checkrtl',
          ruleId: 'checkrtl/intent-not-passed',
          severity: Severity.note,
          message: 'not passed',
          location: SourceLocation(file: 'cdc.yaml', line: 1, column: 1),
        );
        final out = await _engine(
          yosys,
          extension: _FixedExtension(
            const CheckrtlRunInputs(notes: <Violation>[note]),
          ),
        ).run(_request()).toList();
        expect(out.first, note);
        expect(out.where((v) => v.ruleId == 'checkrtl/cdc'), hasLength(1));
        expect(out.last.ruleId, 'checkrtl/summary');
      });

      test('it is asked again on every run', () async {
        final yosys = _StubYosys(<_Answer>[_twoFlop]);
        final extension = _FixedExtension(CheckrtlRunInputs.none);
        final engine = _engine(yosys, extension: extension);
        await engine.run(_request()).toList();
        await engine.run(_request()).toList();
        expect(extension.prepared, 2);
      });

      for (final (what, inputs) in <(String, CheckrtlRunInputs)>[
        (
          'an argument with white space',
          const CheckrtlRunInputs(arguments: <String>['-sdc', 'a b.sdc']),
        ),
        (
          'a file name with a directory',
          const CheckrtlRunInputs(
            files: <CheckrtlGeneratedFile>[
              CheckrtlGeneratedFile(
                option: '-waivers',
                name: '../w.json',
                contents: waivers,
              ),
            ],
          ),
        ),
        (
          'an option with a semicolon',
          const CheckrtlRunInputs(
            files: <CheckrtlGeneratedFile>[
              CheckrtlGeneratedFile(
                option: '-waivers;',
                name: 'w.json',
                contents: waivers,
              ),
            ],
          ),
        ),
      ]) {
        test('$what fails the run before Yosys starts', () async {
          final yosys = _StubYosys(<_Answer>[_twoFlop]);
          await expectLater(
            _engine(
              yosys,
              extension: _FixedExtension(inputs),
            ).run(_request()).toList(),
            throwsA(isA<EngineRunFailedException>()),
          );
          expect(yosys.calls, isEmpty);
        });
      }
    });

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

    test('checkrtl refusing a rule is a bad option, not the design', () async {
      // Recorded: the plugin at 8c22b051 asked for `-rule nosuchrule`, as an
      // older plugin answers a rule added after it.
      final yosys = _StubYosys(<_Answer>[
        _Answer(exitCode: 1, stderr: _fixture('unknown_rule.stderr')),
      ]);
      final out = await _engine(yosys).run(_request()).toList();
      expect(out, hasLength(1));
      expect(out.single.ruleId, 'checkrtl/bad-option');
      expect(out.single.raw[Violation.analysisFailedKey], isTrue);
      expect(
        out.single.message,
        "checkrtl refused its arguments: checkrtl: unknown rule 'nosuchrule'.",
      );
      expect(out.single.message, isNot(contains('could not read the design')));
    });

    test('an option checkrtl does not take is a bad option', () async {
      final yosys = _StubYosys(<_Answer>[
        _Answer(exitCode: 1, stderr: _fixture('unknown_option.stderr')),
      ]);
      final out = await _engine(yosys).run(_request()).toList();
      expect(out.single.ruleId, 'checkrtl/bad-option');
      expect(out.single.raw[Violation.analysisFailedKey], isTrue);
      expect(
        out.single.message,
        allOf(
          contains('Unknown option or option in arguments.'),
          contains('(in: checkrtl -rule clocks -all -max-violations 0 '),
          contains('-nosuchoption x'),
        ),
      );
    });

    test('checkrtl unable to write its report fails the engine', () async {
      final yosys = _StubYosys(<_Answer>[
        const _Answer(
          exitCode: 1,
          stderr: "ERROR: checkrtl: cannot write '/r/report.json'.\n",
        ),
      ]);
      await expectLater(
        _engine(yosys).run(_request()).toList(),
        throwsA(
          isA<EngineRunFailedException>().having(
            (e) => e.reason,
            'reason',
            contains("cannot write '/r/report.json'"),
          ),
        ),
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

  group('a temp directory whose path has a space', () {
    // As on Windows for a user named "First Last": the system temp directory
    // is under C:\Users\First Last\. checkrtl keeps the quotes of a quoted
    // path, so the report goes in bare, relative to where Yosys runs.
    late Directory profile;
    late Directory temp;
    late Directory project;

    setUp(() {
      profile = _scratch.createTempSync('First Last ');
      temp = Directory(p.join(profile.path, 'Temp'))..createSync();
      project = Directory(p.join(profile.path, 'project'))..createSync();
    });

    LintRunRequest inProject() => LintRunRequest(
      sourceFiles: <String>[p.join(_fixtures, 'cdc_two_flop.v')],
      binary: EngineBinaryConfig(
        source: EngineBinarySource.custom,
        path: _plugin,
      ),
      language: HdlLanguage.verilog,
      topModule: 'cdc_two_flop',
      projectRoot: project.path,
    );

    test('a run names the report relative to the project', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      final out = await CheckrtlEngine(
        processRunner: yosys,
        tempDirectory: temp,
      ).run(inProject()).toList();
      expect(out.where((v) => v.ruleId == 'checkrtl/cdc'), hasLength(1));
      expect(out.last.ruleId, 'checkrtl/summary');
      expect(yosys.workingDirectories.single, project.path);
      final report = yosys.reportArguments.single;
      expect(report, isNot(contains(' ')));
      expect(p.isRelative(report), isTrue);
      expect(
        p.split(report).take(2).toList(),
        <String>['..', 'Temp'],
      );
    });

    test('the probe names its report relative to its own directory', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      final result = await CheckrtlEngine(
        processRunner: yosys,
        tempDirectory: temp,
      ).probe(plugin: _plugin, yosysBinary: const EngineBinaryConfig.system());
      expect(result.ok, isTrue, reason: result.failure);
      expect(yosys.reportArguments.single, 'probe.json');
      expect(yosys.workingDirectories.single, contains('First Last'));
    });

    test('with nothing in common, the scratch files go where a script can '
        'name them', () async {
      final yosys = _StubYosys(<_Answer>[_twoFlop]);
      final out = await CheckrtlEngine(
        processRunner: yosys,
        tempDirectory: temp,
      ).run(_request()).toList();
      expect(out.where((v) => v.ruleId == 'checkrtl/cdc'), hasLength(1));
      final report = yosys.reportArguments.single;
      expect(report, isNot(contains(' ')));
      expect(p.isAbsolute(report), isTrue);
      // Both the directory made under the temp directory and the one used
      // instead are gone.
      expect(temp.listSync(), isEmpty);
      expect(Directory(p.dirname(report)).existsSync(), isFalse);
    });

    test('scriptPath keeps a bare path and refuses what it cannot carry', () {
      expect(
        CheckrtlEngine.scriptPath(
          '/tmp/a/report.json',
          workingDirectory: '/p',
          what: 'x',
        ),
        '/tmp/a/report.json',
      );
      expect(
        CheckrtlEngine.scriptPath(
          p.join(temp.path, 'r.json'),
          workingDirectory: project.path,
          what: 'x',
        ),
        p.join('..', 'Temp', 'r.json'),
      );
      expect(
        () => CheckrtlEngine.scriptPath(
          p.join(temp.path, 'r.json'),
          workingDirectory: null,
          what: 'x',
        ),
        throwsArgumentError,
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
