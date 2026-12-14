// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/services/engines/svlint/svlint_default_ruleset.dart';
import 'package:lintcrux/services/engines/svlint/svlint_engine.dart';
import 'package:path/path.dart' as p;

import '../fake_process_runner.dart';

/// One finding as svlint prints it with no output flag.
const List<String> _failBlock = <String>[
  'Fail: non_blocking_assignment_in_always_comb',
  '   --> top.sv:7:3',
  '  |',
  '7 |   always_comb begin',
  '  |   ^^^^^^^^^^^ hint  : Remove non-blocking assignment in `always_comb`.',
  '  |               reason: Scheduling between blocking and non-blocking assignments is non-deterministic.',
  '',
];

void main() {
  group('SvlintEngine', () {
    test('identifies itself with the engine id and display name', () {
      final engine = SvlintEngine();
      expect(engine.id, 'svlint');
      expect(engine.displayName, 'Svlint');
    });

    test('declares SystemVerilog + Verilog support', () {
      final engine = SvlintEngine();
      expect(
        engine.capabilities.supportedLanguages,
        {HdlLanguage.systemVerilog, HdlLanguage.verilog},
      );
      // Svlint has no JSON mode; the engine parses its default report.
      expect(engine.capabilities.emitsStructuredOutput, isFalse);
      expect(engine.capabilities.supportsConfigFile, isTrue);
    });

    test('run streams parsed violations from the default report', () async {
      // Exit 1 is how svlint says "a rule failed"; it is not a failure.
      final fake = FakeProcessRunner()
        ..stdoutLines = _failBlock
        ..exitCode = 1;
      final engine = SvlintEngine(
        runner: fake,
        projectRoot: '/work/sv',
      );
      final violations = await engine
          .run(
            const LintRunRequest(
              sourceFiles: ['/work/sv/top.sv'],
              binary: EngineBinaryConfig.system(),
              language: HdlLanguage.systemVerilog,
            ),
          )
          .toList();
      expect(violations, hasLength(1));
      expect(
        violations.single.ruleId,
        'svlint/non_blocking_assignment_in_always_comb',
      );
      expect(violations.single.location.file, '/work/sv/top.sv');
      expect(violations.single.location.line, 7);
    });

    test('run invokes svlint with the sources and no output flag', () async {
      // `--output-format` is not an svlint option: svlint exits 2 on it and
      // lints nothing, which is how every run came back clean.
      final fake = FakeProcessRunner();
      final engine = SvlintEngine(runner: fake);
      await engine
          .run(
            const LintRunRequest(
              sourceFiles: ['/x/a.sv', '/x/b.sv'],
              binary: EngineBinaryConfig.system(),
              language: HdlLanguage.systemVerilog,
            ),
          )
          .toList();
      final inv = fake.invocations.single;
      expect(inv.executable, 'svlint');
      expect(inv.arguments, isNot(contains('--output-format')));
      expect(inv.arguments, isNot(contains('json')));
      expect(inv.arguments, containsAllInOrder(['/x/a.sv', '/x/b.sv']));
    });

    test('a clean run exits 0 and yields nothing', () async {
      final fake = FakeProcessRunner();
      final violations = await SvlintEngine(runner: fake)
          .run(
            const LintRunRequest(
              sourceFiles: ['/x/a.sv'],
              binary: EngineBinaryConfig.system(),
              language: HdlLanguage.systemVerilog,
            ),
          )
          .toList();
      expect(violations, isEmpty);
    });

    test(
      'a non-zero exit with no finding is an engine failure, not a clean run',
      () async {
        // What svlint prints for an option it does not know (exit 2).
        final fake = FakeProcessRunner()
          ..stderrLines = const <String>[
            "error: Found argument '--output-format' which wasn't expected, or isn't valid in this context",
            '',
            'USAGE:',
            '    svlint [OPTIONS] [--] [FILES]...',
          ]
          ..exitCode = 2;
        await expectLater(
          SvlintEngine(runner: fake)
              .run(
                const LintRunRequest(
                  sourceFiles: ['/x/a.sv'],
                  binary: EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                ),
              )
              .toList(),
          throwsA(
            isA<EngineRunFailedException>()
                .having((e) => e.engineId, 'engineId', 'svlint')
                .having((e) => e.exitCode, 'exitCode', 2)
                .having(
                  (e) => e.reason,
                  'reason',
                  startsWith("error: Found argument '--output-format'"),
                ),
          ),
        );
      },
    );

    test('a missing source file is an engine failure', () async {
      final fake = FakeProcessRunner()
        ..stdoutLines = const <String>[
          'Error: No such file or directory (os error 2)',
        ]
        ..exitCode = 2;
      await expectLater(
        SvlintEngine(runner: fake)
            .run(
              const LintRunRequest(
                sourceFiles: ['/x/missing.sv'],
                binary: EngineBinaryConfig.system(),
                language: HdlLanguage.systemVerilog,
              ),
            )
            .toList(),
        throwsA(
          isA<EngineRunFailedException>().having(
            (e) => e.reason,
            'reason',
            'Error: No such file or directory (os error 2)',
          ),
        ),
      );
    });

    test('a non-zero exit with no output names the exit code', () async {
      final fake = FakeProcessRunner()..exitCode = 101;
      await expectLater(
        SvlintEngine(runner: fake)
            .run(
              const LintRunRequest(
                sourceFiles: ['/x/a.sv'],
                binary: EngineBinaryConfig.system(),
                language: HdlLanguage.systemVerilog,
              ),
            )
            .toList(),
        throwsA(
          isA<EngineRunFailedException>().having(
            (e) => e.reason,
            'reason',
            'exited 101 with no output',
          ),
        ),
      );
    });

    test(
      'explicit configPath option overrides .svlint.toml detection',
      () async {
        final fake = FakeProcessRunner();
        final engine = SvlintEngine(runner: fake);
        await engine
            .run(
              const LintRunRequest(
                sourceFiles: ['/x/a.sv'],
                binary: EngineBinaryConfig.system(),
                language: HdlLanguage.systemVerilog,
                options: {'configPath': '/x/custom-svlint.toml'},
              ),
            )
            .toList();
        final args = fake.invocations.single.arguments;
        expect(
          args,
          containsAllInOrder(['--config', '/x/custom-svlint.toml']),
        );
      },
    );

    test('.svlint.toml at project root is auto-picked-up', () async {
      final dir = Directory.systemTemp.createTempSync('svlint-engine-');
      try {
        File('${dir.path}/.svlint.toml').writeAsStringSync('# test fixture\n');
        final fake = FakeProcessRunner();
        final engine = SvlintEngine(
          runner: fake,
          projectRoot: dir.path,
        );
        await engine
            .run(
              LintRunRequest(
                sourceFiles: ['${dir.path}/a.sv'],
                binary: const EngineBinaryConfig.system(),
                language: HdlLanguage.systemVerilog,
              ),
            )
            .toList();
        final args = fake.invocations.single.arguments;
        expect(args, contains('--config'));
        // The .svlint.toml path should be present somewhere in the
        // argument list right after --config.
        final idx = args.indexOf('--config');
        expect(args[idx + 1], endsWith('.svlint.toml'));
      } finally {
        dir.deleteSync(recursive: true);
      }
    });

    group('a project with no .svlint.toml', () {
      late Directory dir;
      setUp(() => dir = Directory.systemTemp.createTempSync('svlint-nocfg-'));
      tearDown(() => dir.deleteSync(recursive: true));

      Future<List<String>> argsFor(
        LintRunRequest request,
        FakeProcessRunner fake,
      ) async {
        await SvlintEngine(runner: fake).run(request).toList();
        return fake.invocations.single.arguments;
      }

      LintRunRequest request({
        EngineBinaryConfig binary = const EngineBinaryConfig.system(),
        Map<String, Object?> options = const <String, Object?>{},
      }) => LintRunRequest(
        sourceFiles: ['${dir.path}/a.sv'],
        binary: binary,
        language: HdlLanguage.systemVerilog,
        projectRoot: dir.path,
        options: options,
      );

      test(
        'runs svlint with the default functional set, not every rule',
        () async {
          final args = await argsFor(request(), FakeProcessRunner());
          final idx = args.indexOf('--config');
          expect(idx, isNonNegative);
          expect(p.basename(args[idx + 1]), 'svlint-default.toml');
          // The file is for this run only.
          expect(File(args[idx + 1]).existsSync(), isFalse);
        },
      );

      test('the default set holds no contradictory or style rule', () {
        final rules = RegExp(
          r'^([a-z_0-9]+) = true$',
          multiLine: true,
        ).allMatches(kSvlintDefaultRuleset).map((m) => m.group(1)!).toSet();
        expect(rules, isNotEmpty);
        for (final r in rules) {
          expect(r, isNot(startsWith('re_')), reason: r);
          expect(r, isNot(startsWith('prefix_')), reason: r);
          expect(r, isNot(startsWith('header_')), reason: r);
        }
        for (final contradictory in const <String>[
          'keyword_forbidden_logic',
          'keyword_forbidden_always_ff',
          'keyword_forbidden_always_comb',
          'uppercamelcase_module',
          'eventlist_or',
          'eventlist_comma_always_ff',
        ]) {
          expect(rules, isNot(contains(contradictory)));
        }
        expect(rules, contains('blocking_assignment_in_always_ff'));
      });

      test('a project .svlint.toml still wins unchanged', () async {
        File('${dir.path}/.svlint.toml').writeAsStringSync('[option]\n');
        final args = await argsFor(request(), FakeProcessRunner());
        expect(args[args.indexOf('--config') + 1], '${dir.path}/.svlint.toml');
      });

      test('an explicit configPath still wins', () async {
        final args = await argsFor(
          request(options: {'configPath': '/x/mine.toml'}),
          FakeProcessRunner(),
        );
        expect(args.where((a) => a == '--config'), hasLength(1));
        expect(args, contains('/x/mine.toml'));
      });

      test('a --config in the extra arguments is not overridden', () async {
        final args = await argsFor(
          request(
            binary: const EngineBinaryConfig.system(
              extraArgs: ['--config', '/x/theirs.toml'],
            ),
          ),
          FakeProcessRunner(),
        );
        expect(args.where((a) => a == '--config'), hasLength(1));
        expect(args, contains('/x/theirs.toml'));
      });

      test('a .svlint.toml in a parent directory is left to svlint', () async {
        final sub = Directory('${dir.path}/sub')..createSync();
        File('${dir.path}/.svlint.toml').writeAsStringSync('[option]\n');
        final fake = FakeProcessRunner();
        await SvlintEngine(runner: fake)
            .run(
              LintRunRequest(
                sourceFiles: ['${sub.path}/a.sv'],
                binary: const EngineBinaryConfig.system(),
                language: HdlLanguage.systemVerilog,
                projectRoot: sub.path,
              ),
            )
            .toList();
        expect(fake.invocations.single.arguments, isNot(contains('--config')));
      });
    });

    test('custom binary path is honored', () async {
      final fake = FakeProcessRunner();
      final engine = SvlintEngine(runner: fake);
      await engine
          .run(
            const LintRunRequest(
              sourceFiles: ['/x/a.sv'],
              binary: EngineBinaryConfig(
                source: EngineBinarySource.custom,
                path: '/opt/svlint-0.9.3/svlint',
              ),
              language: HdlLanguage.systemVerilog,
            ),
          )
          .toList();
      expect(
        fake.invocations.single.executable,
        '/opt/svlint-0.9.3/svlint',
      );
    });

    test(
      'throws EngineNotAvailableException when binary cannot be launched',
      () async {
        final fake = FakeProcessRunner()
          ..onStartThrows = const ProcessException(
            'svlint',
            ['/x/a.sv'],
            'No such file or directory',
          );
        final engine = SvlintEngine(runner: fake);
        await expectLater(
          engine
              .run(
                const LintRunRequest(
                  sourceFiles: ['/x/a.sv'],
                  binary: EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                ),
              )
              .toList(),
          throwsA(
            isA<EngineNotAvailableException>().having(
              (e) => e.engineId,
              'engineId',
              'svlint',
            ),
          ),
        );
      },
    );

    test('cancel kills an in-progress subprocess', () async {
      final fake = FakeProcessRunner()
        ..holdOpen = true
        ..stdoutLines = _failBlock;
      final engine = SvlintEngine(runner: fake);
      final future = engine
          .run(
            const LintRunRequest(
              sourceFiles: ['/x/a.sv'],
              binary: EngineBinaryConfig.system(),
              language: HdlLanguage.systemVerilog,
            ),
          )
          .toList();
      await Future<void>.delayed(Duration.zero);
      await Future<void>.delayed(Duration.zero);
      engine.cancel();
      await future;
      expect(fake.lastProcess!.killed, isTrue);
    });

    test('cancel before run is a no-op (does not crash)', () {
      SvlintEngine(runner: FakeProcessRunner()).cancel();
    });

    test('detectVersion returns the trimmed first non-empty line', () async {
      final fake = FakeProcessRunner()..stdoutLines = const ['svlint 0.9.3'];
      final engine = SvlintEngine(runner: fake);
      final version = await engine.detectVersion(
        const EngineBinaryConfig.system(),
      );
      expect(version, 'svlint 0.9.3');
    });

    test('detectVersion returns null on subprocess error', () async {
      final fake = FakeProcessRunner()..exitCode = 1;
      final engine = SvlintEngine(runner: fake);
      final version = await engine.detectVersion(
        const EngineBinaryConfig.system(),
      );
      expect(version, isNull);
    });
  });

  group('SvlintEngine integration with real binary', () {
    final skip = _svlintOnPath() ? false : 'svlint not on PATH';

    test(
      'detectVersion against system svlint',
      () async {
        final engine = SvlintEngine();
        final version = await engine.detectVersion(
          const EngineBinaryConfig.system(),
        );
        expect(version, isNotNull);
        expect(version!.trim(), isNotEmpty);
      },
      skip: skip,
    );

    // The unit tests above run on canned output. This is the one test that
    // exercises the real invocation end to end, so a flag svlint rejects, or
    // a report shape it no longer prints, fails here rather than as a clean
    // run on a user's machine.
    test(
      'lints a file with a known violation and reports it',
      () async {
        final dir = Directory.systemTemp.createTempSync('svlint-real-');
        try {
          // A config of our own so the finding set does not depend on the
          // rules a future svlint enables by default.
          File('${dir.path}/.svlint.toml').writeAsStringSync(
            '[option]\n\n[textrules]\n\n[syntaxrules]\n'
            'blocking_assignment_in_always_ff = true\n',
          );
          final source = File('${dir.path}/top.sv')
            ..writeAsStringSync(
              'module top (input logic clk, output logic q);\n'
              '  always_ff @(posedge clk) begin\n'
              '    q = ~q;\n'
              '  end\n'
              'endmodule\n',
            );
          final violations = await SvlintEngine(projectRoot: dir.path)
              .run(
                LintRunRequest(
                  sourceFiles: <String>[source.path],
                  binary: const EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                  projectRoot: dir.path,
                ),
              )
              .toList();
          expect(violations, hasLength(1));
          expect(
            violations.single.ruleId,
            'svlint/blocking_assignment_in_always_ff',
          );
          expect(violations.single.location.file, source.path);
          expect(violations.single.location.line, 2);
          expect(violations.single.message, isNotEmpty);
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
      skip: skip,
    );

    // svlint with no configuration enables every rule it has: a clean
    // design came back with hundreds of warnings no code could satisfy.
    test(
      'a clean design with no .svlint.toml reports nothing',
      () async {
        final dir = Directory.systemTemp.createTempSync('svlint-real-');
        try {
          final source = File('${dir.path}/top.sv')
            ..writeAsStringSync(
              'module top (input logic clk, input logic d, '
              'output logic q);\n'
              '  always_ff @(posedge clk) begin\n'
              '    q <= d;\n'
              '  end\n'
              'endmodule\n',
            );
          final violations = await SvlintEngine(projectRoot: dir.path)
              .run(
                LintRunRequest(
                  sourceFiles: <String>[source.path],
                  binary: const EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                  projectRoot: dir.path,
                ),
              )
              .toList();
          expect(violations, isEmpty);
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
      skip: skip,
    );

    test(
      'the default set still catches a functional defect',
      () async {
        final dir = Directory.systemTemp.createTempSync('svlint-real-');
        try {
          final source = File('${dir.path}/top.sv')
            ..writeAsStringSync(
              'module top (input logic clk, output logic q);\n'
              '  always_ff @(posedge clk) begin\n'
              '    q = ~q;\n'
              '  end\n'
              'endmodule\n',
            );
          final violations = await SvlintEngine(projectRoot: dir.path)
              .run(
                LintRunRequest(
                  sourceFiles: <String>[source.path],
                  binary: const EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                  projectRoot: dir.path,
                ),
              )
              .toList();
          expect(
            violations.map((v) => v.ruleId),
            contains('svlint/blocking_assignment_in_always_ff'),
          );
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
      skip: skip,
    );

    test(
      'a source svlint cannot open is an engine failure',
      () async {
        final dir = Directory.systemTemp.createTempSync('svlint-real-');
        try {
          File('${dir.path}/.svlint.toml').writeAsStringSync('[option]\n');
          await expectLater(
            SvlintEngine(projectRoot: dir.path)
                .run(
                  LintRunRequest(
                    sourceFiles: <String>['${dir.path}/does_not_exist.sv'],
                    binary: const EngineBinaryConfig.system(),
                    language: HdlLanguage.systemVerilog,
                    projectRoot: dir.path,
                  ),
                )
                .toList(),
            throwsA(isA<EngineRunFailedException>()),
          );
        } finally {
          dir.deleteSync(recursive: true);
        }
      },
      skip: skip,
    );
  });

  group('SvlintEngine project root', () {
    late Directory root;

    setUp(() {
      root = Directory.systemTemp.createTempSync('lintcrux_svlint_root_');
      File('${root.path}/.svlint.toml').writeAsStringSync('[option]\n');
    });

    tearDown(() {
      if (root.existsSync()) root.deleteSync(recursive: true);
    });

    test('a root .svlint.toml reaches a source outside the root', () async {
      // Constructed the way the registry builds it — with no root — so the
      // request's project root is what finds the config.
      final fake = FakeProcessRunner();
      await SvlintEngine(runner: fake)
          .run(
            LintRunRequest(
              sourceFiles: const ['/elsewhere/ip/fifo.sv'],
              binary: const EngineBinaryConfig.system(),
              language: HdlLanguage.systemVerilog,
              projectRoot: root.path,
            ),
          )
          .toList();
      expect(
        fake.invocations.single.arguments,
        containsAllInOrder(['--config', '${root.path}/.svlint.toml']),
      );
    });

    group('exclude_paths', () {
      LintRunRequest request() => LintRunRequest(
        sourceFiles: <String>[
          '${root.path}/rtl/top.sv',
          '${root.path}/rtl/external_lib/fifo.sv',
          '${root.path}/rtl/external_lib/sub/ram.sv',
          '${root.path}/rtl/uart.sv',
        ],
        binary: const EngineBinaryConfig.system(),
        language: HdlLanguage.systemVerilog,
        projectRoot: root.path,
      );

      Future<List<String>> argv(String toml) async {
        File('${root.path}/.svlint.toml').writeAsStringSync(toml);
        final fake = FakeProcessRunner();
        await SvlintEngine(runner: fake).run(request()).toList();
        return fake.invocations.single.arguments;
      }

      test('drops the sources the list names and keeps the rest', () async {
        final args = await argv(
          '[option]\nexclude_paths = ["external_lib/"]\n\n[rules]\n',
        );
        expect(
          args,
          containsAllInOrder(<String>[
            '--config',
            '${root.path}/.svlint.toml',
            '${root.path}/rtl/top.sv',
            '${root.path}/rtl/uart.sv',
          ]),
        );
        expect(args.where((a) => a.contains('external_lib')), isEmpty);
      });

      test(
        'a pattern is a regular expression over the relative path',
        () async {
          // A literal string, over several lines, with a comment and a
          // trailing comma: the shapes svlint's own TOML reader accepts.
          const toml = r'''
[option]
exclude_paths = [
  '^rtl/uart\.sv$',  # one file
]
''';
          final args = await argv(toml);
          expect(args, isNot(contains('${root.path}/rtl/uart.sv')));
          expect(args, contains('${root.path}/rtl/top.sv'));
          expect(args, contains('${root.path}/rtl/external_lib/fifo.sv'));
        },
      );

      test('a malformed list leaves the sources unchanged', () async {
        final args = await argv('[option]\nexclude_paths = ["external_lib/"\n');
        expect(
          args,
          containsAllInOrder(request().sourceFiles),
        );
      });

      test(
        'an invalid regular expression leaves the sources unchanged',
        () async {
          final args = await argv(
            '[option]\nexclude_paths = ["external_lib/("]\n',
          );
          expect(args, containsAllInOrder(request().sourceFiles));
        },
      );

      test(
        "the key outside [option] is not svlint's and is ignored",
        () async {
          final args = await argv(
            '[rules]\nexclude_paths = ["external_lib/"]\n',
          );
          expect(args, containsAllInOrder(request().sourceFiles));
        },
      );

      test(
        'a list that names every source is a failed run, not a clean one',
        () async {
          File('${root.path}/.svlint.toml').writeAsStringSync(
            '[option]\nexclude_paths = ["rtl/"]\n',
          );
          final fake = FakeProcessRunner();
          await expectLater(
            SvlintEngine(runner: fake).run(request()).toList(),
            throwsA(
              isA<EngineRunFailedException>().having(
                (e) => e.reason,
                'reason',
                contains('exclude_paths'),
              ),
            ),
          );
          expect(fake.invocations, isEmpty);
        },
      );

      test('Windows paths are matched by their / form', () {
        final engine = SvlintEngine();
        File('${root.path}/.svlint.toml').writeAsStringSync(
          '[option]\nexclude_paths = ["^rtl/external_lib/"]\n',
        );
        final kept = engine.lintedSources(
          const LintRunRequest(
            sourceFiles: <String>[
              r'C:\work\proj\rtl\top.sv',
              r'C:\work\proj\rtl\external_lib\fifo.sv',
            ],
            binary: EngineBinaryConfig.system(),
            language: HdlLanguage.systemVerilog,
          ),
          configPath: '${root.path}/.svlint.toml',
          root: r'C:\work\proj',
          context: p.windows,
        );
        expect(kept, <String>[r'C:\work\proj\rtl\top.sv']);
      });
    });
  });
}

bool _svlintOnPath() {
  final pathVar = Platform.environment['PATH'] ?? '';
  final exe = Platform.isWindows ? 'svlint.exe' : 'svlint';
  for (final dir in pathVar.split(Platform.isWindows ? ';' : ':')) {
    if (dir.isEmpty) continue;
    if (File('$dir${Platform.pathSeparator}$exe').existsSync()) return true;
  }
  return false;
}
