// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/engines/parallel_engine_runner.dart';
import 'package:lintcrux/services/engines/yosys/yosys_engine_budget.dart';
import 'package:lintcrux/services/violations/in_memory_violation_store.dart';
import 'package:path/path.dart' as p;

// The netlist engine around `netlist/iob-flop` and `netlist/sync-in-srl`
// (lintcrux#63): the Yosys run it asks for, the target family setting, and
// the findings on lintcrux#63's `iob_srl`. The stand-in Yosys hands back the
// netlists one real Yosys 0.70 run wrote for it
// (test/fixtures/systemverilog/netlist_mapped/), in the order the script
// asks for them.

const _fixture = 'test/fixtures/systemverilog/netlist_mapped';

/// A Yosys stand-in without yosys-slang: answers the probes, records the
/// script, and writes [snapshots] to the script's `write_json` targets in
/// order (the last one is the runner's own, quoted).
class _FakeYosys implements ProcessRunner {
  _FakeYosys(this.snapshots);

  final List<String> snapshots;
  String? script;
  int runs = 0;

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
      return const ProcessRunResult(
        exitCode: 0,
        stdout: 'ERROR: No such command or cell type: read_slang\n',
        stderr: '',
      );
    }
    if (arguments.length == 1 && arguments.single == '-V') {
      return const ProcessRunResult(
        exitCode: 0,
        stdout: 'Yosys 0.70',
        stderr: '',
      );
    }
    runs++;
    final s = arguments.last;
    script = s;
    final targets = RegExp(
      r'write_json (?:"([^"]+)"|([^\s;]+))',
    ).allMatches(s).map((m) => m.group(1) ?? m.group(2)!).toList();
    for (var i = 0; i < targets.length && i < snapshots.length; i++) {
      File(targets[i]).writeAsStringSync(snapshots[i]);
    }
    return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
  }
}

void main() {
  late Directory temp;
  late String root;
  late String design;
  String recorded(String name) =>
      File(p.join(_fixture, name)).readAsStringSync();

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('netlist-mapped-');
    root = p.join(temp.path, 'project');
    design = p.join(root, 'iob_srl.sv');
    File(p.join(_fixture, 'iob_srl.sv')).copySync(
      (File(design)..createSync(recursive: true)).path,
    );
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  LintRunRequest request(Map<String, Object?> options) => LintRunRequest(
    sourceFiles: <String>[design],
    sourceLanguages: <String, HdlLanguage>{design: HdlLanguage.systemVerilog},
    binary: const EngineBinaryConfig.system(),
    language: HdlLanguage.systemVerilog,
    topModule: 'iob_srl',
    projectRoot: root,
    options: options,
  );

  Future<List<Violation>> run(_FakeYosys yosys, LintRunRequest r) =>
      NetlistEngine(processRunner: yosys, tempDirectory: temp).run(r).toList();

  group('netlist/iob-flop on iob_srl', () {
    test("lintcrux#63's din, dout and led, and y, as warnings at the port "
        'declarations', () async {
      final yosys = _FakeYosys(<String>[recorded('iob_srl.flat.json')]);
      final violations = await run(
        yosys,
        request(const {
          'rules': <String>['iob-flop'],
        }),
      );
      expect(
        {for (final v in violations) v.raw['port']: v.location.line},
        <String, int>{'din': 5, 'dout': 6, 'led': 7, 'y': 10},
      );
      for (final v in violations) {
        expect(v.ruleId, 'netlist/iob-flop');
        expect(v.severity, Severity.warning);
        expect(v.location.file, design);
        expect(v.isAnalysisFailure, isFalse);
        expect(v.message, contains('IOB'));
        expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      }
      final dout = violations.singleWhere((v) => v.raw['port'] == 'dout');
      expect(dout.message, contains('`o_q`'));
      expect(dout.message, contains('`y`'));
      expect(dout.raw['reason'], 'outputFlopShared');
    });

    test('flattens with opt_clean, keeps undefined primitives as black '
        'boxes, and never synthesizes', () async {
      final yosys = _FakeYosys(<String>[recorded('iob_srl.flat.json')]);
      await run(
        yosys,
        request(const {
          'rules': <String>['iob-flop'],
        }),
      );
      expect(
        yosys.script,
        contains('; flatten; opt_expr; opt_clean; opt_dff; opt_clean; '),
      );
      expect(yosys.script, isNot(contains('hierarchy -check')));
      expect(yosys.script, isNot(contains('synth_')));
      expect(yosys.runs, 1);
    });
  });

  group('netlist/sync-in-srl on iob_srl', () {
    test('one error for s1..s3 in an SRL16E, at s1, from one Yosys run that '
        'writes the design before mapping first', () async {
      final yosys = _FakeYosys(<String>[
        recorded('iob_srl.flat.json'),
        recorded('iob_srl.mapped.json'),
      ]);
      final violations = await run(
        yosys,
        request(const {
          'rules': <String>['sync-in-srl'],
          'targetFamily': 'xilinx',
        }),
      );
      final v = violations.single;
      expect(v.ruleId, 'netlist/sync-in-srl');
      expect(v.severity, Severity.error);
      expect(v.isAnalysisFailure, isFalse);
      expect(v.location.file, design);
      expect(v.location.line, 21);
      expect(v.raw['stages'], <String>['s1', 's2', 's3']);
      expect(v.raw['cellType'], 'SRL16E');
      expect(v.raw['depth'], 3);
      expect(v.message, contains('`s1`, `s2`, `s3`'));
      expect(v.message, contains('-nosrl'));
      expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      expect(
        yosys.script,
        matches(
          RegExp(
            r'opt_clean; write_json \S+-flat\.json; '
            'synth_xilinx -flatten -top iob_srl; write_json "',
          ),
        ),
      );
      expect(yosys.runs, 1);
      final left = temp.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.json'),
      );
      expect(left, isEmpty, reason: 'no netlist left behind');
    });

    test('with iob-flop too, one run serves both rules', () async {
      final yosys = _FakeYosys(<String>[
        recorded('iob_srl.flat.json'),
        recorded('iob_srl.mapped.json'),
      ]);
      final violations = await run(
        yosys,
        request(const {
          'rules': <String>['iob-flop', 'sync-in-srl'],
          'targetFamily': 'xilinx',
        }),
      );
      expect(
        violations.where((v) => v.ruleId == 'netlist/iob-flop'),
        hasLength(4),
      );
      expect(
        violations.where((v) => v.ruleId == 'netlist/sync-in-srl'),
        hasLength(1),
      );
      expect(yosys.runs, 1);
    });

    test('without a target family it is said, and Yosys is not started for '
        'it alone', () async {
      final yosys = _FakeYosys(const <String>[]);
      final v = (await run(
        yosys,
        request(const {
          'rules': <String>['sync-in-srl'],
        }),
      )).single;
      expect(v.ruleId, 'netlist/needs-target-family');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('"targetFamily": "xilinx"'));
      expect(v.message, contains('names none'));
      expect(yosys.runs, 0);
    });

    test(
      'a family it does not know is named; the other rules still run',
      () async {
        final yosys = _FakeYosys(<String>[recorded('iob_srl.flat.json')]);
        final violations = await run(
          yosys,
          request(const {
            'rules': <String>['iob-flop', 'sync-in-srl'],
            'targetFamily': 'gowin',
          }),
        );
        final failure = violations.singleWhere((v) => v.isAnalysisFailure);
        expect(failure.ruleId, 'netlist/needs-target-family');
        expect(failure.message, contains('"gowin"'));
        expect(
          violations.where((v) => v.ruleId == 'netlist/iob-flop'),
          hasLength(4),
        );
        expect(yosys.script, isNot(contains('synth_')));
      },
    );
  });

  group('the Yosys time budget', () {
    test('only a run with sync-in-srl and a known family synthesizes', () {
      final engine = NetlistEngine();
      expect(engine, isA<SynthesizingEngine>());
      expect(
        engine.synthesizes(
          request(const {
            'rules': <String>['iob-flop'],
            'targetFamily': 'xilinx',
          }),
        ),
        isFalse,
      );
      expect(
        engine.synthesizes(
          request(const {
            'rules': <String>['netlist/sync-in-srl'],
            'targetFamily': 'xilinx',
          }),
        ),
        isTrue,
      );
      expect(engine.synthesizes(request(const {'rules': 'x'})), isFalse);
    });

    test('sync-in-srl without a family it knows does not synthesize, so it '
        'keeps the elaboration budget', () {
      final engine = NetlistEngine();
      expect(
        engine.synthesizes(
          request(const {
            'rules': <String>['sync-in-srl'],
          }),
        ),
        isFalse,
      );
      expect(
        engine.synthesizes(
          request(const {
            'rules': <String>['sync-in-srl'],
            'targetFamily': 'gowin',
          }),
        ),
        isFalse,
      );
    });

    test('the runner gives a sync-in-srl run the synthesis budget and an '
        'iob-flop run the elaboration budget', () async {
      // 2 MB of source: 8 s at 256 KB/s (so the 120 s engine timeout
      // decides), 256 s at 8 KB/s.
      File(design).writeAsBytesSync(List<int>.filled(2 * 1024 * 1024, 0x20));
      final runner = ParallelEngineRunner(InMemoryViolationStore());
      addTearDown(runner.dispose);
      EngineRunPair pair(Map<String, Object?> options) =>
          EngineRunPair(engine: NetlistEngine(), request: request(options));
      expect(
        await runner.timeoutFor(
          pair(const {
            'rules': <String>['sync-in-srl'],
            'targetFamily': 'xilinx',
          }),
        ),
        const Duration(seconds: 256),
      );
      expect(
        await runner.timeoutFor(
          pair(const {
            'rules': <String>['iob-flop'],
            'targetFamily': 'xilinx',
          }),
        ),
        const Duration(seconds: 120),
      );
    });

    test('synthesis scales at 8 KB/s instead of 256 KB/s', () {
      const bytes = 2 * 1024 * 1024;
      expect(
        YosysEngineBudget.forSourceBytes(bytes),
        const Duration(seconds: 30),
      );
      expect(
        YosysEngineBudget.forSourceBytes(bytes, synthesizes: true),
        const Duration(seconds: 256),
      );
    });
  });

  group('the Yosys plan with the mapped stage', () {
    test('the flattened netlist is written before synthesis, the proc one '
        'before flatten', () {
      final plan = NetlistEngine.yosysPlan(
        NetlistStage.values,
        intermediatePath: '/tmp/a.json',
        flattenedPath: '/tmp/b.json',
        topModule: 'top',
      );
      expect(plan.extraCommands, <String>[
        'write_json /tmp/a.json',
        'flatten',
        'opt_expr',
        'opt_clean',
        'opt_dff',
        'opt_clean',
        'write_json /tmp/b.json',
        'synth_xilinx -flatten -top top',
      ]);
      expect(plan.snapshots, <NetlistStage, String>{
        NetlistStage.proc: '/tmp/a.json',
        NetlistStage.flattened: '/tmp/b.json',
      });
    });

    test('a top that is not a plain identifier is left to -auto-top', () {
      final plan = NetlistEngine.yosysPlan(
        <NetlistStage>[NetlistStage.mapped],
        intermediatePath: '/tmp/a.json',
        topModule: r'\weird top',
      );
      expect(plan.extraCommands.last, 'synth_xilinx -flatten');
    });

    test('the rule catalogue lists both rules, off by default', () {
      expect(
        NetlistRules.all.map((r) => r.id),
        containsAll(<String>['netlist/iob-flop', 'netlist/sync-in-srl']),
      );
      expect(
        NetlistRules.selectionFrom(const <String, Object?>{}).enabled,
        isEmpty,
      );
      expect(NetlistRules.syncInSrl.reads, <NetlistStage>[
        NetlistStage.flattened,
        NetlistStage.mapped,
      ]);
    });
  });
}
