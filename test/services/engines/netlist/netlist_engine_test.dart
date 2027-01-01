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
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
import 'package:lintcrux/services/engines/engine_binary_ids.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/run/engine_run_planner.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

// The netlist engine around its rules: which Yosys it asks for, how a
// project turns rules on, and what it says when it cannot run. The netlist
// the stand-in Yosys hands back is the one real Yosys wrote for lintcrux#71's
// `plant` (test/fixtures/systemverilog/netlist_initial_value/).

const _fixture = 'test/fixtures/systemverilog/netlist_initial_value';
const _unresetFixture = 'test/fixtures/systemverilog/netlist_unreset_control';
const _strobeFixture = 'test/fixtures/systemverilog/netlist_strobe';

/// A Yosys stand-in: answers the version and slang probes, records the
/// script and the slang command file, and either writes [json] where the
/// script asks or fails with [stderr].
class _FakeYosys implements ProcessRunner {
  _FakeYosys({
    this.slang = true,
    this.json,
    this.intermediateJson,
    this.stderr = '',
  });

  final bool slang;
  final String? json;

  /// Written where a `write_json "<path>"` before the last one (the engine's
  /// intermediate snapshot) asks.
  final String? intermediateJson;
  final String stderr;

  String? script;
  String? commandFile;
  int runs = 0;

  /// Every `write_json` path of the last script, the run's own last.
  List<String> snapshotPaths = const <String>[];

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
        stdout: slang
            ? '    read_slang [options] <sources>\n'
            : 'ERROR: No such command or cell type: read_slang\n',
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
    final f = RegExp(r'read_slang -f ([^\s;]+)').firstMatch(s);
    if (f != null) commandFile = File(f.group(1)!).readAsStringSync();
    // Every `write_json` is quoted, the engine's own snapshots included.
    snapshotPaths = <String>[
      for (final m in RegExp('write_json "([^"]+)"').allMatches(s)) m.group(1)!,
    ];
    if (intermediateJson != null) {
      for (final path in snapshotPaths.take(snapshotPaths.length - 1)) {
        File(path).writeAsStringSync(intermediateJson!);
      }
    }
    if (json != null && snapshotPaths.isNotEmpty) {
      File(snapshotPaths.last).writeAsStringSync(json!);
      return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
    }
    return ProcessRunResult(exitCode: 1, stdout: '', stderr: stderr);
  }
}

void main() {
  late Directory temp;
  late String root;
  late String plant;
  final recorded = File(
    p.join(_fixture, 'plant.proc.json'),
  ).readAsStringSync();

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('netlist-engine-');
    root = p.join(temp.path, 'project');
    plant = p.join(root, 'plant.sv');
    File(p.join(_fixture, 'plant.sv')).copySync(
      (File(plant)..createSync(recursive: true)).path,
    );
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  LintRunRequest request({
    Map<String, Object?> options = const <String, Object?>{
      'rules': <String>['initial-value'],
    },
    List<String>? sources,
    List<String> dropped = const <String>[],
  }) {
    final files = sources ?? <String>[plant];
    return LintRunRequest(
      sourceFiles: files,
      sourceLanguages: <String, HdlLanguage>{
        for (final s in files)
          s: s.endsWith('.sv')
              ? HdlLanguage.systemVerilog
              : HdlLanguage.verilog,
      },
      droppedSources: dropped,
      binary: const EngineBinaryConfig.system(),
      language: HdlLanguage.systemVerilog,
      projectRoot: root,
      options: options,
    );
  }

  Future<List<Violation>> run(_FakeYosys yosys, LintRunRequest r) =>
      NetlistEngine(processRunner: yosys, tempDirectory: temp).run(r).toList();

  group('netlist/initial-value on plant', () {
    test('three warnings, at the declarations, in the project file', () async {
      final violations = await run(_FakeYosys(json: recorded), request());
      expect(violations, hasLength(3));
      expect(
        {for (final v in violations) v.raw['signal']: v.location.line},
        <String, int>{'q': 2, 'cnt': 3, 'flag': 4},
      );
      for (final v in violations) {
        expect(v.ruleId, 'netlist/initial-value');
        expect(v.severity, Severity.warning);
        expect(v.location.file, plant);
        expect(v.isAnalysisFailure, isFalse);
        expect(v.message, contains('EX2478'));
        expect(v.message, contains('Gowin'));
        expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      }
    });

    test('the output port is named as one, with its value', () async {
      final violations = await run(_FakeYosys(json: recorded), request());
      final q = violations.singleWhere((v) => v.raw['signal'] == 'q');
      expect(q.message, startsWith('The output port `q` of module `plant`'));
      expect(q.message, contains("1'b0"));
      expect(q.raw['port'], 'output');
      expect(q.raw[MergeKey.rawKey], 'init/signal:plant.q');
    });

    test('reads SystemVerilog with yosys-slang and keeps initial values: no '
        '--ignore-initial, and the netlist straight after proc', () async {
      final yosys = _FakeYosys(json: recorded);
      await run(yosys, request());
      expect(yosys.script, contains('read_slang -f '));
      final lines = LineSplitter.split(yosys.commandFile!).toList();
      expect(lines, contains('--ignore-assertions'));
      expect(lines, isNot(contains('--ignore-initial')));
      expect(yosys.script, contains('; proc; write_json'));
      expect(yosys.script, isNot(contains('flatten')));
      expect(yosys.script, isNot(contains('opt')));
      expect(yosys.runs, 1);
    });

    test('without yosys-slang it falls back to read_verilog -sv', () async {
      final yosys = _FakeYosys(slang: false, json: recorded);
      await run(yosys, request());
      expect(yosys.script, contains('read_verilog -sv'));
    });

    test('leaves no netlist behind', () async {
      await run(_FakeYosys(json: recorded), request());
      final left = temp.listSync().whereType<File>().where(
        (f) => f.path.endsWith('.json'),
      );
      expect(left, isEmpty);
    });

    test('the rule can be named with its prefix', () async {
      final violations = await run(
        _FakeYosys(json: recorded),
        request(
          options: const {
            'rules': <String>['netlist/initial-value'],
          },
        ),
      );
      expect(violations, hasLength(3));
    });
  });

  group('netlist/unreset-control', () {
    String flat(String design) => File(
      p.join(_unresetFixture, '$design.flat.json'),
    ).readAsStringSync();
    LintRunRequest unresetRequest(String design) {
      final source = p.join(root, '$design.sv');
      File(p.join(_unresetFixture, '$design.sv')).copySync(source);
      return request(
        sources: <String>[source],
        options: const <String, Object?>{
          'rules': <String>['unreset-control'],
        },
      );
    }

    test('stall: one warning on vld, at the block that writes it, naming '
        'its own enable and where it is', () async {
      final yosys = _FakeYosys(json: flat('stall'));
      final v = (await run(yosys, unresetRequest('stall'))).single;
      expect(v.ruleId, 'netlist/unreset-control');
      expect(v.severity, Severity.warning);
      expect(v.isAnalysisFailure, isFalse);
      expect(v.location.file, p.join(root, 'stall.sv'));
      expect(v.location.line, 5);
      expect(v.message, startsWith('`vld` in module `stall` has no reset'));
      expect(v.message, contains('its own enable'));
      expect(v.message, contains('stall.sv:5'));
      expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      expect(v.raw['register'], 'vld');
      expect(v.raw['control_port'], 'EN');
      expect(v.raw['path'], isA<List<Object?>>());
      expect(v.raw['path'] as List<Object?>, isNotEmpty);
      expect(v.raw[MergeKey.rawKey], 'unreset/reg:stall.vld');
    });

    test('reads the netlist after flatten; opt_expr; opt_clean; opt_dff; '
        'opt_clean, in one run', () async {
      final yosys = _FakeYosys(json: flat('stall'));
      await run(yosys, unresetRequest('stall'));
      expect(
        yosys.script,
        contains(
          '; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; write_json',
        ),
      );
      expect(yosys.runs, 1);
    });

    test(
      "the issue's module t is silent; without ~vld it reports data",
      () async {
        expect(
          await run(_FakeYosys(json: flat('t')), unresetRequest('t')),
          isEmpty,
        );
        final v = (await run(
          _FakeYosys(json: flat('t_unmasked')),
          unresetRequest('t_unmasked'),
        )).single;
        expect(v.raw['register'], 'data');
        expect(v.location.line, 11);
        expect(v.raw[MergeKey.rawKey], 'unreset/reg:t.data');
      },
    );

    test('noreset_ctrl: c1, c2 and c3 reported, c4 silent; the control a '
        'flop reaches is named with its register', () async {
      final violations = await run(
        _FakeYosys(json: flat('noreset_ctrl')),
        unresetRequest('noreset_ctrl'),
      );
      final byRegister = {for (final v in violations) v.raw['register']: v};
      expect(byRegister.keys.toSet(), <String>{'vld', 'mode', 'clr'});
      expect(byRegister['mode']!.message, contains('the enable of `cnt`'));
      expect(byRegister['mode']!.location.line, 25);
      expect(byRegister['vld']!.location.line, 20);
      expect(byRegister['clr']!.location.line, 31);
    });

    test('both rules: one Yosys run writes the proc netlist first', () async {
      final yosys = _FakeYosys(
        json: flat('stall'),
        intermediateJson: recorded,
      );
      final r = unresetRequest('stall');
      final violations = await run(
        yosys,
        LintRunRequest(
          sourceFiles: r.sourceFiles,
          sourceLanguages: r.sourceLanguages,
          binary: r.binary,
          language: r.language,
          projectRoot: r.projectRoot,
          options: const <String, Object?>{
            'rules': <String>['unreset-control', 'initial-value'],
          },
        ),
      );
      expect(yosys.runs, 1);
      expect(
        violations.map((v) => v.ruleId),
        <String>[
          'netlist/initial-value',
          'netlist/initial-value',
          'netlist/initial-value',
          'netlist/unreset-control',
        ],
      );
    });
  });

  group('vendor primitives under yosys-slang (lintcrux#63)', () {
    // yosys-slang refuses an instance of a module no source defines and its
    // --ignore-unknown-modules is removed, so the engine defines the Xilinx
    // primitives as black boxes before it reads.
    late String ioPrims;
    final ioJson = File(
      p.join(
        'test/fixtures/systemverilog/netlist_mapped',
        'io_prims.flat.json',
      ),
    ).readAsStringSync();

    setUp(() {
      ioPrims = p.join(root, 'io_prims.sv');
      File(
        p.join('test/fixtures/systemverilog/netlist_mapped', 'io_prims.sv'),
      ).copySync(ioPrims);
    });

    LintRunRequest ioRequest(String rule) => request(
      sources: <String>[ioPrims],
      options: <String, Object?>{
        'rules': <String>[rule],
      },
    );

    test('iob-flop under slang reads the black-box libraries before '
        'read_slang', () async {
      final yosys = _FakeYosys(json: ioJson);
      final violations = await run(yosys, ioRequest('iob-flop'));
      expect(violations.where((v) => v.isAnalysisFailure), isEmpty);
      expect(
        yosys.script,
        matches(
          RegExp(
            r'^read_verilog -lib "\+/xilinx/cells_xtra\.v"; '
            r'read_verilog -lib "[^"]+-prims\.v"; read_slang -f ',
          ),
        ),
      );
      // The flop declarations are a temporary file, gone with the run.
      expect(
        temp.listSync().whereType<File>().where(
          (f) => f.path.endsWith('-prims.v'),
        ),
        isEmpty,
      );
      // The libraries' unused modules stay out of the snapshot, and an
      // instance may override a parameter slang cannot see on a black box.
      expect(yosys.script, contains('; hierarchy -purge_lib -auto-top; '));
      expect(yosys.script, isNot(contains('hierarchy -check')));
      expect(
        LineSplitter.split(yosys.commandFile!),
        contains('-Wno-undefined-param-override'),
      );
    });

    test('a temporary directory that cannot be written is a finding, not a '
        'stream error', () async {
      final gone = Directory(p.join(temp.path, 'vanished'));
      final yosys = _FakeYosys(json: ioJson);
      final violations = await NetlistEngine(
        processRunner: yosys,
        tempDirectory: gone,
      ).run(ioRequest('iob-flop')).toList();
      final failure = violations.singleWhere((v) => v.isAnalysisFailure);
      expect(failure.ruleId, 'netlist/elaboration-failed');
      expect(failure.message, contains(gone.path));
      expect(yosys.runs, 0);
    });

    test('a rule that needs no black boxes reads none', () async {
      final yosys = _FakeYosys(json: recorded);
      await run(yosys, request());
      expect(yosys.script, isNot(contains('read_verilog -lib')));
      expect(yosys.script, isNot(contains('-purge_lib')));
      expect(
        yosys.commandFile,
        isNot(contains('-Wno-undefined-param-override')),
      );
    });

    test(
      'the built-in reader keeps the instance itself: no libraries',
      () async {
        final yosys = _FakeYosys(slang: false, json: ioJson);
        await run(yosys, ioRequest('iob-flop'));
        expect(yosys.script, isNot(contains('read_verilog -lib')));
        expect(yosys.script, isNot(contains('hierarchy -check')));
      },
    );
  });

  group('a temporary directory with white space in its path', () {
    // lintcrux#71: a Windows user name with a space puts the temp directory
    // under a path Yosys would split at the space.
    late Directory spaced;
    setUp(() {
      spaced = Directory(
        p.join(temp.path, 'Jane Doe', 'AppData Temp'),
      )..createSync(recursive: true);
    });

    test('a two-stage yosys-slang run writes both snapshots, quoted, and '
        'reports no elaboration failure', () async {
      final yosys = _FakeYosys(
        json: File(
          p.join(_unresetFixture, 'stall.flat.json'),
        ).readAsStringSync(),
        intermediateJson: recorded,
      );
      final source = p.join(root, 'stall.sv');
      File(p.join(_unresetFixture, 'stall.sv')).copySync(source);
      final violations =
          await NetlistEngine(
                processRunner: yosys,
                tempDirectory: spaced,
              )
              .run(
                LintRunRequest(
                  sourceFiles: <String>[source],
                  sourceLanguages: <String, HdlLanguage>{
                    source: HdlLanguage.systemVerilog,
                  },
                  binary: const EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                  projectRoot: root,
                  options: const <String, Object?>{
                    'rules': <String>['unreset-control', 'initial-value'],
                  },
                ),
              )
              .toList();
      expect(
        violations.where((v) => v.isAnalysisFailure),
        isEmpty,
        reason: violations.map((v) => v.message).join('\n'),
      );
      expect(yosys.runs, 1);
      // `read_slang -f` takes no quoted name, so its command file goes where
      // the path has no white space.
      final command = RegExp(
        'read_slang -f ([^;]+);',
      ).firstMatch(yosys.script!)!.group(1)!;
      expect(command, isNot(contains(' ')));
      expect(yosys.commandFile, contains('stall.sv'));
      expect(File(command).existsSync(), isFalse);
      // The proc snapshot, then the run's own netlist: two paths, each under
      // the directory with the space and quoted in the script.
      expect(yosys.snapshotPaths, hasLength(2));
      for (final path in yosys.snapshotPaths) {
        expect(path, startsWith(spaced.path));
        expect(yosys.script, contains('write_json "$path"'));
      }
      expect(
        violations.map((v) => v.ruleId).toSet(),
        <String>{'netlist/initial-value', 'netlist/unreset-control'},
      );
    });

    test('a path with a quote is still said as a finding, not a stream '
        'error', () async {
      final bad = Directory(p.join(temp.path, 'q"uote'));
      // A double quote cannot be a directory name on Windows, but can on the
      // platforms this suite runs on in CI.
      if (Platform.isWindows) return;
      bad.createSync(recursive: true);
      final yosys = _FakeYosys(json: recorded, intermediateJson: recorded);
      final violations =
          await NetlistEngine(
                processRunner: yosys,
                tempDirectory: bad,
              )
              .run(
                LintRunRequest(
                  sourceFiles: <String>[plant],
                  sourceLanguages: <String, HdlLanguage>{
                    plant: HdlLanguage.systemVerilog,
                  },
                  binary: const EngineBinaryConfig.system(),
                  language: HdlLanguage.systemVerilog,
                  projectRoot: root,
                  options: const <String, Object?>{
                    'rules': <String>['unreset-control', 'initial-value'],
                  },
                ),
              )
              .toList();
      final failure = violations.singleWhere((v) => v.isAnalysisFailure);
      expect(failure.ruleId, 'netlist/elaboration-failed');
      expect(failure.message, contains('quote, a semicolon or a newline'));
      expect(yosys.runs, 0);
    });
  });

  group('netlist/strobe-from-logic and netlist/enable-from-logic', () {
    late String strobeSv;
    late String fanoutSv;
    late String decodeSv;
    final strobeJson = File(
      p.join(_strobeFixture, 'strobe.flat.json'),
    ).readAsStringSync();
    final fanoutJson = File(
      p.join(_strobeFixture, 'fanout.flat.json'),
    ).readAsStringSync();
    final decodeJson = File(
      p.join(_strobeFixture, 'decode.flat.json'),
    ).readAsStringSync();

    setUp(() {
      strobeSv = p.join(root, 'strobe.sv');
      fanoutSv = p.join(root, 'fanout.sv');
      decodeSv = p.join(root, 'decode.sv');
      File(p.join(_strobeFixture, 'strobe.sv')).copySync(strobeSv);
      File(p.join(_strobeFixture, 'fanout.sv')).copySync(fanoutSv);
      File(p.join(_strobeFixture, 'decode.sv')).copySync(decodeSv);
    });

    test('the issue example in name mode is exactly one warning, on '
        'tick_bad, at its compare', () async {
      final yosys = _FakeYosys(json: strobeJson);
      final violations = await run(
        yosys,
        request(
          sources: <String>[strobeSv],
          options: const <String, Object?>{
            'rules': <String>['strobe-from-logic'],
          },
        ),
      );
      expect(violations, hasLength(1));
      final v = violations.single;
      expect(v.ruleId, 'netlist/strobe-from-logic');
      expect(v.severity, Severity.warning);
      expect(v.isAnalysisFailure, isFalse);
      expect(v.location.file, strobeSv);
      expect(v.location.line, 13);
      expect(v.relatedLocations.single.line, 8, reason: 'the declaration');
      expect(
        v.message,
        startsWith(r'`tick_bad` is driven by a compare (`$eq`)'),
      );
      expect(v.message, contains('not a flop'));
      expect(v.message, contains('Its fan-out is 1 cell input'));
      expect(v.message, contains('the enable of 1 register (8 flip-flops)'));
      expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      expect(v.raw['signal'], 'tick_bad');
      expect(v.raw['driver'], r'$eq');
      expect(v.raw['fan_out'], 1);
      expect(v.raw['enable_registers'], 1);
      expect(v.raw.containsKey(MergeKey.rawKey), isFalse);
    });

    test('the flattened netlist is asked for: flatten, opt_expr, opt_clean, '
        'opt_dff, opt_clean, then write_json', () async {
      final yosys = _FakeYosys(json: strobeJson);
      await run(
        yosys,
        request(
          sources: <String>[strobeSv],
          options: const <String, Object?>{
            'rules': <String>['strobe-from-logic'],
          },
        ),
      );
      expect(
        yosys.script,
        contains(
          '; proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean; write_json',
        ),
      );
      expect(yosys.script, isNot(contains('opt_merge')));
      expect(yosys.runs, 1);
    });

    test('a name list from the project is used: without tick in it, '
        'tick_bad is not checked', () async {
      final violations = await run(
        _FakeYosys(json: strobeJson),
        request(
          sources: <String>[strobeSv],
          options: const <String, Object?>{
            'rules': <String>['strobe-from-logic'],
            'strobeNames': <String>['*_stb'],
          },
        ),
      );
      expect(violations, isEmpty);
    });

    test('structural mode at the default threshold reports the state decode '
        'that is the enable of five registers', () async {
      final violations = await run(
        _FakeYosys(json: decodeJson),
        request(
          sources: <String>[decodeSv],
          options: const <String, Object?>{
            'rules': <String>['enable-from-logic'],
          },
        ),
      );
      expect(violations, hasLength(1));
      final v = violations.single;
      expect(v.ruleId, 'netlist/enable-from-logic');
      expect(v.location.file, decodeSv);
      expect(v.location.line, 20);
      expect(
        v.message,
        startsWith(
          r'A net the design does not name, driven by a compare (`$eq`), is '
          'the enable of 5 registers (40 flip-flops), at or above the fan-out '
          'threshold of 4.',
        ),
      );
      expect(v.message, contains('enableFanOut'));
      expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      expect(v.raw['threshold'], 4);
      expect(v.raw['enable_registers'], 5);
      expect(v.raw['counter_tick'], isFalse);
      expect(v.raw.containsKey('signal'), isFalse);
    });

    test('the project threshold is used: at six the state decode is '
        'silent', () async {
      final violations = await run(
        _FakeYosys(json: decodeJson),
        request(
          sources: <String>[decodeSv],
          options: const <String, Object?>{
            'rules': <String>['enable-from-logic'],
            'enableFanOut': 6,
          },
        ),
      );
      expect(violations, isEmpty);
    });

    test('a counter tick is reported whatever the project threshold, and '
        'says so', () async {
      final violations = await run(
        _FakeYosys(json: fanoutJson),
        request(
          sources: <String>[fanoutSv],
          options: const <String, Object?>{
            'rules': <String>['enable-from-logic'],
            'enableFanOut': 8,
          },
        ),
      );
      expect(violations.map((v) => v.location.line), <int>[34, 41]);
      final v = violations.last;
      expect(
        v.message,
        startsWith(
          r'A net the design does not name, driven by a compare (`$eq`), is '
          'the enable of 3 registers (24 flip-flops), and its logic compares '
          'a counter with a constant: a counter tick, reported from 2 '
          'registers whatever the fan-out threshold.',
        ),
      );
      expect(v.message, isNot(contains('enableFanOut')));
      expect(v.message, isNot(contains('—')), reason: 'no em dashes');
      expect(v.raw['counter_tick'], isTrue);
      expect(v.raw['threshold'], 8);
    });

    test('both rules read one flattened netlist from one Yosys run', () async {
      final yosys = _FakeYosys(json: fanoutJson);
      final violations = await run(
        yosys,
        request(
          sources: <String>[fanoutSv],
          options: const <String, Object?>{
            'rules': <String>['strobe-from-logic', 'enable-from-logic'],
            'enableFanOut': 3,
          },
        ),
      );
      expect(yosys.runs, 1);
      expect(
        violations.map((v) => (v.ruleId, v.location.line)),
        <(String, int)>[
          ('netlist/enable-from-logic', 34),
          ('netlist/enable-from-logic', 41),
        ],
      );
    });

    for (final bad in <String, Map<String, Object?>>{
      'a threshold of zero': const {
        'rules': <String>['enable-from-logic'],
        'enableFanOut': 0,
      },
      'a name list that is a string': const {
        'rules': <String>['strobe-from-logic'],
        'strobeNames': 'tick',
      },
    }.entries) {
      test(
        '${bad.key} is one analysis failure, and Yosys is never started',
        () async {
          final yosys = _FakeYosys(json: strobeJson);
          final v = (await run(
            yosys,
            request(sources: <String>[strobeSv], options: bad.value),
          )).single;
          expect(v.ruleId, 'netlist/invalid-option');
          expect(v.isAnalysisFailure, isTrue);
          expect(v.message, startsWith('Netlist rules did not run: '));
          expect(yosys.runs, 0);
        },
      );
    }

    test('a setting for a rule that is off is not checked', () async {
      final violations = await run(
        _FakeYosys(json: recorded),
        request(
          options: const <String, Object?>{
            'rules': <String>['initial-value'],
            'enableFanOut': 'many',
          },
        ),
      );
      expect(violations, hasLength(3));
      expect(violations.every((v) => !v.isAnalysisFailure), isTrue);
    });
  });
  group('when nothing can be checked', () {
    test('no rule enabled is one analysis failure that says how to turn one '
        'on, and Yosys is never started', () async {
      final yosys = _FakeYosys(json: recorded);
      final v = (await run(
        yosys,
        request(options: const <String, Object?>{}),
      )).single;
      expect(v.ruleId, 'netlist/no-rules-enabled');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('"rules": ["initial-value"]'));
      expect(yosys.runs, 0);
    });

    test('a misspelled rule is one analysis failure naming it', () async {
      final yosys = _FakeYosys(json: recorded);
      final v = (await run(
        yosys,
        request(
          options: const {
            'rules': <String>['initial-values'],
          },
        ),
      )).single;
      expect(v.ruleId, 'netlist/unknown-rule');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('`initial-values`'));
      expect(v.message, contains('`initial-value`'));
      expect(yosys.runs, 0);
    });

    for (final malformed in <String, Object>{
      'a string': 'initial-value',
      'a map': const <String, Object?>{},
    }.entries) {
      test('rules given as ${malformed.key}, not a list, is one analysis '
          'failure saying so', () async {
        final yosys = _FakeYosys(json: recorded);
        final v = (await run(
          yosys,
          request(options: <String, Object?>{'rules': malformed.value}),
        )).single;
        expect(v.ruleId, 'netlist/unknown-rule');
        expect(v.isAnalysisFailure, isTrue);
        expect(v.message, contains('must be a list of rule names'));
        expect(yosys.runs, 0);
      });
    }

    test('a design with VHDL removed is refused', () async {
      final vhd = p.join(root, 'core.vhd');
      final v = (await run(
        _FakeYosys(json: recorded),
        request(dropped: <String>[vhd]),
      )).single;
      expect(v.ruleId, 'netlist/unsupported-sources');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.location.file, vhd);
    });

    test('a design Yosys refuses is an elaboration failure', () async {
      final v = (await run(
        _FakeYosys(stderr: 'ERROR: failed to open file rom.hex'),
        request(),
      )).single;
      expect(v.ruleId, 'netlist/elaboration-failed');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.message, contains('rom.hex'));
      expect(v.message, contains('yosys-slang'));
    });

    test('a package design without yosys-slang names the frontend', () async {
      final pkg = p.join(root, 'types_pkg.sv');
      File(pkg).writeAsStringSync('package types_pkg;\nendpackage\n');
      final v = (await run(
        _FakeYosys(slang: false, stderr: 'ERROR: syntax error'),
        request(sources: <String>[pkg, plant]),
      )).single;
      expect(v.ruleId, 'netlist/needs-slang-frontend');
      expect(v.isAnalysisFailure, isTrue);
      expect(v.location.file, pkg);
      expect(v.message, contains('OSS CAD Suite'));
    });

    test('an unreadable netlist is an analysis failure, never clean', () async {
      final v = (await run(
        _FakeYosys(json: '{"modules": {"plant": {'),
        request(),
      )).single;
      expect(v.ruleId, 'netlist/elaboration-failed');
      expect(v.isAnalysisFailure, isTrue);
    });
  });

  group('the Yosys plan', () {
    test('a proc-stage rule alone writes the netlist straight after proc', () {
      final plan = NetlistEngine.yosysPlan(<NetlistStage>[
        NetlistStage.proc,
      ], intermediatePath: '/tmp/a.json');
      expect(plan.extraCommands, isEmpty);
      expect(plan.intermediate, isNull);
    });

    test('a flattened-stage rule alone runs flatten; opt_expr; opt_clean; '
        'opt_dff; opt_clean, and no opt_merge', () {
      final plan = NetlistEngine.yosysPlan(<NetlistStage>[
        NetlistStage.flattened,
      ], intermediatePath: '/tmp/a.json');
      expect(plan.extraCommands, <String>[
        'flatten',
        'opt_expr',
        'opt_clean',
        'opt_dff',
        'opt_clean',
      ]);
      expect(plan.intermediate, isNull);
    });

    test('both stages are one run with the proc netlist written before '
        'flatten', () {
      final plan = NetlistEngine.yosysPlan(
        <NetlistStage>[NetlistStage.proc, NetlistStage.flattened],
        intermediatePath: '/tmp/a.json',
      );
      expect(plan.extraCommands, <String>[
        'write_json "/tmp/a.json"',
        'flatten',
        'opt_expr',
        'opt_clean',
        'opt_dff',
        'opt_clean',
      ]);
      expect(plan.intermediate, NetlistStage.proc);
    });

    test('an intermediate path with white space is quoted, never split', () {
      final plan = NetlistEngine.yosysPlan(
        <NetlistStage>[NetlistStage.proc, NetlistStage.flattened],
        intermediatePath: '/tmp/with space/a.json',
      );
      expect(plan.extraCommands.first, 'write_json "/tmp/with space/a.json"');
      expect(plan.snapshots[NetlistStage.proc], '/tmp/with space/a.json');
    });

    test('one with a semicolon, a quote or a newline is refused, which '
        'crux_yosys refuses in a path', () {
      for (final path in <String>['/tmp/a;b/a.json', '/tmp/a"b.json', '/t\n']) {
        expect(
          () => NetlistEngine.yosysPlan(
            <NetlistStage>[NetlistStage.proc, NetlistStage.flattened],
            intermediatePath: path,
          ),
          throwsArgumentError,
          reason: path,
        );
      }
    });
  });

  test('the engine is off by default and runs Yosys', () {
    final engine = NetlistEngine();
    expect(engine.capabilities.runsOnlyWithEnabledRules, isTrue);
    expect(engine.capabilities.elaboratesWithYosys, isTrue);
    expect(engine.capabilities.cacheable, isFalse);
    expect(binaryEngineIdFor('netlist'), 'yosys');
  });

  test('off by default in the shipped registry: a project that turns no '
      'rule on plans every engine but netlist', () {
    final registry = defaultEngineRegistry();
    const project = LintProject(
      name: 'design',
      rootPath: '/repo',
      sourceFiles: <String>['/repo/top.sv'],
    );
    List<String> planned(LintProject project) => <String>[
      for (final pair
          in const EngineRunPlanner()
              .plan(
                project: project,
                registry: registry,
                binaryConfigFor: (_) => const EngineBinaryConfig.system(),
              )
              .pairs)
        pair.engine.id,
    ];
    expect(planned(project), isNot(contains('netlist')));
    expect(
      planned(project),
      containsAll(<String>['verilator', 'yosys', 'cdc', 'constraints']),
    );
    expect(
      planned(
        project.copyWith(
          perEngineOptions: const {
            'netlist': <String, Object?>{
              'rules': <String>['initial-value'],
            },
          },
        ),
      ),
      contains('netlist'),
    );
  });
}
