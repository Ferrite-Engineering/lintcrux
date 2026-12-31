// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/constraints/constraints_engine.dart';
import 'package:path/path.dart' as p;

// The engine around the checks: what it does before it asks Yosys for
// anything, what it does with each way Yosys can end, and that it never
// reports "did not run" as a pass.

/// A fake Yosys. It writes [json] where the script's `write_json` points and
/// exits with [exitCode]; [spawns] counts the runs.
class _FakeYosys implements ProcessRunner {
  _FakeYosys({this.json, this.exitCode = 0, this.stderr = ''});

  final String? json;
  final int exitCode;
  final String stderr;
  int spawns = 0;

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
    spawns++;
    if (arguments.length >= 3 && arguments[0] == '-q' && arguments[1] == '-p') {
      final match = RegExp('write_json "([^"]+)"').firstMatch(arguments[2]);
      final data = json;
      if (match != null && data != null && exitCode == 0) {
        File(match.group(1)!).writeAsStringSync(data);
      }
    }
    return ProcessRunResult(exitCode: exitCode, stdout: '', stderr: stderr);
  }
}

String _topJson() => jsonEncode(<String, Object?>{
  'modules': <String, Object?>{
    'top': <String, Object?>{
      'attributes': <String, Object?>{
        'top': '00000000000000000000000000000001',
      },
      'ports': <String, Object?>{
        'clk': {
          'direction': 'input',
          'bits': [2],
        },
        'led': {
          'direction': 'output',
          'bits': [3, 4],
        },
      },
      'netnames': <String, Object?>{
        'clk': {
          'bits': [2],
          'attributes': {'src': 'top.v:3.5-3.8'},
        },
        'led': {
          'bits': [3, 4],
          'attributes': {'src': 'top.v:4.5-4.8'},
        },
      },
    },
  },
});

void main() {
  late Directory dir;
  setUp(() => dir = Directory.systemTemp.createTempSync('constraints_engine_'));
  tearDown(() => dir.deleteSync(recursive: true));

  String write(String name, String text) {
    final path = p.join(dir.path, name);
    File(path).writeAsStringSync(text);
    return path;
  }

  LintRunRequest request({
    List<String>? constraints,
    String? top = 'top',
    List<String> dropped = const <String>[],
  }) => LintRunRequest(
    sourceFiles: [p.join(dir.path, 'top.v')],
    droppedSources: dropped,
    binary: const EngineBinaryConfig.system(),
    language: HdlLanguage.verilog,
    topModule: top,
    projectRoot: dir.path,
    constraintFiles: constraints ?? const <String>[],
  );

  Future<List<Violation>> run(LintRunRequest r, _FakeYosys yosys) =>
      ConstraintsEngine(
        processRunner: yosys,
        tempDirectory: dir,
      ).run(r).toList();

  test('the engine declares what it is', () {
    final engine = ConstraintsEngine();
    expect(engine.id, 'constraints');
    expect(engine.capabilities.cacheable, isFalse);
    expect(engine.capabilities.supportedLanguages, {
      HdlLanguage.verilog,
      HdlLanguage.systemVerilog,
    });
  });

  test('no constraint files: no finding and no Yosys run', () async {
    final yosys = _FakeYosys();
    expect(await run(request(), yosys), isEmpty);
    expect(yosys.spawns, 0);
  });

  test(
    'constraint files and no top module: did not run, exit-3 marker',
    () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final yosys = _FakeYosys();
      final v = (await run(
        request(constraints: [pins], top: null),
        yosys,
      )).single;
      expect(v.ruleId, 'constraints/no-top-module');
      expect(v.severity, Severity.error);
      expect(v.isAnalysisFailure, isTrue);
      expect(v.location.file, pins);
      expect(yosys.spawns, 0);
    },
  );

  test('an empty top module name is no top module', () async {
    final pins = write('pins.pcf', 'set_io clk 1\n');
    final v = (await run(
      request(constraints: [pins], top: ''),
      _FakeYosys(),
    )).single;
    expect(v.ruleId, 'constraints/no-top-module');
  });

  test(
    'sources the engine does not read: did not run, no elaboration',
    () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final yosys = _FakeYosys();
      final v = (await run(
        request(constraints: [pins], dropped: ['pkg.vhd']),
        yosys,
      )).single;
      expect(v.ruleId, 'constraints/unsupported-sources');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('pkg.vhd'));
      expect(yosys.spawns, 0);
    },
  );

  group('a constraint file that cannot be read', () {
    test('missing', () async {
      final yosys = _FakeYosys(json: _topJson());
      final v = (await run(
        request(constraints: [p.join(dir.path, 'gone.pcf')]),
        yosys,
      )).single;
      expect(v.ruleId, 'constraints/constraint-file-unreadable');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('does not exist'));
      expect(yosys.spawns, 0, reason: 'a bad file costs no elaboration');
    });

    test('a directory', () async {
      final sub = Directory(p.join(dir.path, 'pins.pcf'))..createSync();
      final v = (await run(
        request(constraints: [sub.path]),
        _FakeYosys(json: _topJson()),
      )).single;
      expect(v.ruleId, 'constraints/constraint-file-unreadable');
      expect(v.message, contains('not a regular file'));
    });

    test('an extension that is none of the six', () async {
      final pins = write('pins.ucf', 'x');
      final v = (await run(
        request(constraints: [pins]),
        _FakeYosys(json: _topJson()),
      )).single;
      expect(v.ruleId, 'constraints/constraint-file-unreadable');
      expect(v.message, contains('.pcf, .lpf, .cst, .ccf, .sdc, .xdc'));
    });

    test('over the size bound', () async {
      final pins = p.join(dir.path, 'big.pcf');
      final raf = File(pins).openSync(mode: FileMode.write)
        ..truncateSync(kMaxConstraintFileBytes + 1)
        ..closeSync();
      expect(raf, isNotNull);
      final yosys = _FakeYosys(json: _topJson());
      final v = (await run(request(constraints: [pins]), yosys)).single;
      expect(v.ruleId, 'constraints/constraint-file-unreadable');
      expect(v.message, contains('larger than'));
      expect(yosys.spawns, 0);
    });
  });

  group('elaboration', () {
    test("a design Yosys rejects: did not run, with Yosys's text", () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final v = (await run(
        request(constraints: [pins]),
        _FakeYosys(exitCode: 1, stderr: 'ERROR: syntax error near ;'),
      )).single;
      expect(v.ruleId, 'constraints/elaboration-failed');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('syntax error near ;'));
    });

    test('a Yosys that cannot be started is an engine failure, never a '
        'finding', () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final runner = _ThrowingRunner();
      expect(
        ConstraintsEngine(
          processRunner: runner,
          tempDirectory: dir,
        ).run(request(constraints: [pins])).toList(),
        throwsA(isA<EngineNotAvailableException>()),
      );
    });

    test('a netlist without the top module: did not run', () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final v = (await run(
        request(constraints: [pins], top: 'other'),
        _FakeYosys(json: '{"modules": {"x": {}}}'),
      )).single;
      expect(v.ruleId, 'constraints/elaboration-failed');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('`other`'));
    });
  });

  group('findings', () {
    test('sit on the constraint file line and column, port declarations on '
        'the RTL', () async {
      final pins = write(
        'pins.pcf',
        'set_io clk 1\nset_io  ledd[0] 2\nset_io led[9] 3\n',
      );
      final violations = await run(
        request(constraints: [pins]),
        _FakeYosys(json: _topJson()),
      );
      final byRule = {for (final v in violations) v.ruleId: v};
      expect(byRule.keys, {
        'constraints/unknown-port',
        'constraints/bit-out-of-range',
        'constraints/unconstrained-port',
      });

      final unknown = byRule['constraints/unknown-port']!;
      expect(unknown.location.file, pins);
      expect(unknown.location.line, 2);
      expect(unknown.location.column, 9);
      expect(unknown.severity, Severity.error);
      expect(unknown.message, contains('Did you mean `led`?'));
      expect(unknown.isAnalysisFailure, isFalse);

      final range = byRule['constraints/bit-out-of-range']!;
      expect(range.location.line, 3);

      final unconstrained = byRule['constraints/unconstrained-port']!;
      expect(unconstrained.severity, Severity.warning);
      expect(unconstrained.location.file, 'top.v');
      expect(unconstrained.location.line, 4);
    });

    test('a clean design and file produce no finding', () async {
      final pins = write(
        'pins.pcf',
        'set_io clk 1\nset_io led[0] 2\nset_io led[1] 3\n',
      );
      final v = await run(
        request(constraints: [pins]),
        _FakeYosys(json: _topJson()),
      );
      expect(v, isEmpty);
    });

    test('Yosys is asked for the top module of the request', () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final recorder = _RecordingRunner(_topJson());
      await ConstraintsEngine(
        processRunner: recorder,
        tempDirectory: dir,
      ).run(request(constraints: [pins])).toList();
      expect(recorder.script, contains('hierarchy -check -top top'));
      expect(
        recorder.script,
        isNot(contains('flatten')),
        reason: 'the ports of the top module need no flattening',
      );
    });

    test('an XDC is checked against the nets of the netlist', () async {
      final xdc = write(
        'board.xdc',
        'create_clock -period 10 [get_ports clk]\n'
            'set_output_delay -clock clk 1 [get_ports led*]\n'
            'set_false_path -to [get_nets {led nope}]\n',
      );
      final v = (await run(
        request(constraints: [xdc]),
        _FakeYosys(json: _topJson()),
      )).single;
      expect(v.ruleId, 'constraints/object-not-found');
      expect(v.severity, Severity.warning);
      expect(v.location.file, xdc);
      expect(v.location.line, 3);
      expect(v.raw['object'], 'nope');
      expect(v.raw['constraint_file'], xdc);
    });

    test('an SDC adds a flattened elaboration and the clock checks on it, at '
        'the RTL lines', () async {
      // The recorded flattened netlist of the i60 clock fixture, for both
      // runs: it has only black-box instances, so it is also its own
      // unflattened form. Expected lines from the fixture's RTL: the undriven
      // nclk flop at 14, the clk_c flop at 17, the BUFGMUX at 21, the fabric
      // multiplexer at 27.
      final netlist = File(
        p.join(
          'test',
          'fixtures',
          'constraints_clocks',
          'i60_clocks.flat.json',
        ),
      ).readAsStringSync();
      final sdc = write(
        'i60_clocks.sdc',
        File(
          p.join('test', 'fixtures', 'constraints_clocks', 'i60_clocks.sdc'),
        ).readAsStringSync(),
      );
      final yosys = _ScriptedYosys(netlist);
      final violations = await ConstraintsEngine(
        processRunner: yosys,
        tempDirectory: dir,
      ).run(request(constraints: [sdc], top: 'i60_clocks')).toList();
      expect(yosys.scripts, hasLength(2));
      expect(yosys.scripts.first, isNot(contains('flatten')));
      expect(yosys.scripts.last, contains('flatten'));
      final clocks = [
        for (final v in violations)
          if (const {
            'constraints/undriven-clock',
            'constraints/no-clock',
            'constraints/clock-mux-unclocked-input',
            'constraints/clock-mux-in-fabric',
          }.contains(v.ruleId))
            '${v.ruleId}|${v.location.file}|${v.location.line}',
      ]..sort();
      expect(clocks, [
        'constraints/clock-mux-in-fabric|i60_clocks.sv|27',
        'constraints/clock-mux-unclocked-input|i60_clocks.sv|21',
        'constraints/no-clock|i60_clocks.sv|17',
        'constraints/undriven-clock|i60_clocks.sv|14',
      ]);
      final undriven = violations.singleWhere(
        (v) => v.ruleId == 'constraints/undriven-clock',
      );
      expect(undriven.severity, Severity.error);
      expect(undriven.raw['merge_key'], 'unconstrained/clock:nclk');
    });

    group('unknown-clock and the clocks an MMCM derives', () {
      // mmcm_clocks.sv: a clocking wizard's MMCM derives two clocks, which
      // Vivado names after the nets on the MMCM outputs, clk_out1_clk_wiz_0
      // and clk_out2_clk_wiz_0 (the fixture's header); by pin they are
      // u_wiz/u_mmcm/CLKOUT0 and CLKOUT1. No create_clock declares them.
      // The recorded flattened netlist serves both runs: the ports of the
      // top are the same, and a get_clocks query reads no net.
      const declared =
          'create_clock -name clk_in -period 10 [get_ports clk_in]\n'
          'create_clock -name clk_b -period 8 [get_ports clk_b]\n';
      Future<List<Violation>> mmcm(String groups, {bool failFlatten = false}) {
        final netlist = File(
          p.join(
            'test',
            'fixtures',
            'constraints_clocks',
            'mmcm_clocks.flat.json',
          ),
        ).readAsStringSync();
        final xdc = write('mmcm.xdc', '$declared$groups');
        return ConstraintsEngine(
          processRunner: _ScriptedYosys(netlist, failFlatten: failFlatten),
          tempDirectory: dir,
        ).run(request(constraints: [xdc], top: 'mmcm_clocks')).toList();
      }

      List<Violation> unknownClocks(List<Violation> violations) => [
        for (final v in violations)
          if (v.ruleId == 'constraints/unknown-clock') v,
      ];

      test('a group in Vivado names for the derived clocks: no '
          'unknown-clock', () async {
        final violations = await mmcm(
          'set_clock_groups -logically_exclusive '
          '-group [get_clocks clk_out1_clk_wiz_0] '
          '-group [get_clocks clk_out2_clk_wiz_0]\n',
        );
        expect(unknownClocks(violations), isEmpty);
      });

      test('a group naming the derived clocks by MMCM pin: no '
          'unknown-clock', () async {
        final violations = await mmcm(
          'set_clock_groups -physically_exclusive '
          '-group [get_clocks u_wiz/u_mmcm/CLKOUT0] '
          '-group [get_clocks u_wiz/u_mmcm/CLKOUT1]\n',
        );
        expect(unknownClocks(violations), isEmpty);
      });

      test('a misspelled clock is still unknown', () async {
        final violations = await mmcm(
          'set_clock_groups -logically_exclusive '
          '-group [get_clocks clk_out1_clk_wiz_O] '
          '-group [get_clocks clk_out2_clk_wiz_0]\n',
        );
        final v = unknownClocks(violations).single;
        expect(v.severity, Severity.note);
        expect(v.location.line, 3);
        expect(v.raw['object'], 'clk_out1_clk_wiz_O');
      });

      test('with no flattened netlist read, the note stays', () async {
        final violations = await mmcm(
          'set_clock_groups -logically_exclusive '
          '-group [get_clocks clk_out1_clk_wiz_0] '
          '-group [get_clocks clk_out2_clk_wiz_0]\n',
          failFlatten: true,
        );
        expect(
          violations.where((v) => v.isAnalysisFailure).single.message,
          contains('clock checks'),
        );
        expect(
          <Object?>{for (final v in unknownClocks(violations)) v.raw['object']},
          <Object?>{'clk_out1_clk_wiz_0', 'clk_out2_clk_wiz_0'},
        );
      });

      test('a Yosys that cannot be started for the flattened run: the '
          'findings so far, with the note, then the failure', () async {
        final netlist = File(
          p.join(
            'test',
            'fixtures',
            'constraints_clocks',
            'mmcm_clocks.flat.json',
          ),
        ).readAsStringSync();
        final xdc = write(
          'mmcm.xdc',
          '${declared}set_clock_groups -logically_exclusive '
              '-group [get_clocks clk_out1_clk_wiz_0] '
              '-group [get_clocks clk_out2_clk_wiz_0]\n',
        );
        final seen = <Violation>[];
        Object? error;
        try {
          await ConstraintsEngine(
                processRunner: _ScriptedYosys(netlist, throwOnFlatten: true),
                tempDirectory: dir,
              )
              .run(request(constraints: [xdc], top: 'mmcm_clocks'))
              .forEach(seen.add);
        } on Object catch (e) {
          error = e;
        }
        expect(error, isNotNull);
        expect(unknownClocks(seen), hasLength(2));
      });
    });

    test('a flattened elaboration Yosys rejects: did not run', () async {
      final sdc = write(
        'timing.sdc',
        'create_clock -period 10 [get_ports clk]\n',
      );
      final yosys = _ScriptedYosys(_topJson(), failFlatten: true);
      final violations = await ConstraintsEngine(
        processRunner: yosys,
        tempDirectory: dir,
      ).run(request(constraints: [sdc])).toList();
      final failed = violations.singleWhere((v) => v.isAnalysisFailure);
      expect(failed.ruleId, 'constraints/elaboration-failed');
      expect(failed.message, contains('clock checks'));
    });

    test('a pin file alone needs no flattened elaboration', () async {
      final pins = write('pins.pcf', 'set_io clk 1\n');
      final yosys = _ScriptedYosys(_topJson());
      await ConstraintsEngine(
        processRunner: yosys,
        tempDirectory: dir,
      ).run(request(constraints: [pins])).toList();
      expect(yosys.scripts, hasLength(1));
    });

    test('an SDC with no delays gets one I/O delay summary', () async {
      final sdc = write(
        'timing.sdc',
        'create_clock -period 10 [get_ports clk]\n',
      );
      final v = (await run(
        request(constraints: [sdc]),
        _FakeYosys(json: _topJson()),
      )).single;
      expect(v.ruleId, 'constraints/missing-io-delay');
      expect(v.severity, Severity.note);
      expect(v.message, '1 output port has no set_output_delay: `led`.');
      expect(v.raw['outputs_without_delay'], ['led']);
    });
  });
}

class _ThrowingRunner implements ProcessRunner {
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
  }) async => throw ProcessException(executable, arguments, 'not found');
}

/// A fake Yosys that writes [json] for every run and records each script;
/// with [failFlatten] a run whose script flattens exits 1 instead, and with
/// [throwOnFlatten] it cannot be started.
class _ScriptedYosys implements ProcessRunner {
  _ScriptedYosys(
    this.json, {
    this.failFlatten = false,
    this.throwOnFlatten = false,
  });

  final String json;
  final bool failFlatten;
  final bool throwOnFlatten;
  final List<String> scripts = <String>[];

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
    if (arguments.length < 3 || arguments[1] != '-p') {
      return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
    }
    final script = arguments[2];
    scripts.add(script);
    if (throwOnFlatten && script.contains('flatten')) {
      throw ProcessException(executable, arguments, 'not found');
    }
    if (failFlatten && script.contains('flatten')) {
      return const ProcessRunResult(
        exitCode: 1,
        stdout: '',
        stderr: 'ERROR: flatten failed',
      );
    }
    final match = RegExp('write_json "([^"]+)"').firstMatch(script);
    if (match != null) File(match.group(1)!).writeAsStringSync(json);
    return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
  }
}

class _RecordingRunner extends _FakeYosys {
  _RecordingRunner(String json) : super(json: json);

  String script = '';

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
  }) {
    if (arguments.length >= 3) script = arguments[2];
    return super.run(
      executable,
      arguments,
      workingDirectory: workingDirectory,
      environment: environment,
    );
  }
}
