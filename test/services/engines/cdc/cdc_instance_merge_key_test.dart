// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The merge key of a crossing captured by a register inside an instance.
//
// After `flatten` the CDC engine knows such a register by its instance path
// (`u_go1.s1`); the checkrtl engine names it by the module that declares it
// (`sync2.s1`). The engine reads the module of each instance from the
// `$scopeinfo` cells `flatten` leaves, so both name the register the same
// way and the crossing is one row.
//
// The engine runs over Yosys's own netlists of cdc_instances.v
// (test/fixtures/verilog/cdc/, PROVENANCE.md), so nothing here needs Yosys.
// The expected keys come from the RTL: the module that declares the
// capturing register, and that register's name in it. The same keys are
// what the checkrtl plugin writes for these designs (checkrtl_live_test.dart
// proves the merge against the real plugin).

import 'dart:io';

import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/verilog/cdc';

/// A Yosys stand-in that answers the version probe and writes a recorded
/// netlist where the script asks for one.
class _RecordedYosys implements ProcessRunner {
  _RecordedYosys(this.json);

  final String json;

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
    if (arguments.length == 1 && arguments.single == '-V') {
      return const ProcessRunResult(
        exitCode: 0,
        stdout: 'Yosys 0.72',
        stderr: '',
      );
    }
    final out = RegExp('write_json "([^"]+)"').firstMatch(arguments.last);
    if (out == null) {
      return const ProcessRunResult(exitCode: 1, stdout: '', stderr: '');
    }
    File(out.group(1)!).writeAsStringSync(json);
    return const ProcessRunResult(exitCode: 0, stdout: '', stderr: '');
  }
}

String _netlist(String top) => File(
  p.join(_fixture, 'cdc_instances.$top.yosys.json'),
).readAsStringSync();

void main() {
  late Directory temp;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('cdc-inst-key-');
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  /// The engine's findings about crossings (rules other than the summary and
  /// the notes) for the top module [top] of cdc_instances.v.
  Future<List<Violation>> crossings(String top) async {
    final source = File(
      p.join(_fixture, 'cdc_instances.v'),
    ).copySync(p.join(temp.path, 'cdc_instances.v')).path;
    final violations =
        await CdcEngine(
              processRunner: _RecordedYosys(_netlist(top)),
              tempDirectory: temp,
            )
            .run(
              LintRunRequest(
                sourceFiles: <String>[source],
                binary: const EngineBinaryConfig.system(),
                language: HdlLanguage.verilog,
                topModule: top,
                projectRoot: temp.path,
              ),
            )
            .toList();
    final failures = violations.where((v) => v.isAnalysisFailure).toList();
    expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
    return <Violation>[
      for (final v in violations)
        if (v.raw['dst_register'] != null) v,
    ];
  }

  group('recorded netlists of cdc_instances.v', () {
    test('case 1: the crossing into u_go1.s1 is keyed on sync2.s1', () async {
      final found = await crossings('inst_once');
      // `fa & go` enters the synchronizer: logic before its first stage,
      // the flop `s1` of the sync2 instance u_go1, written by the block at
      // line 15. It is the design's one crossing.
      expect(found, hasLength(1));
      final v = found.singleWhere((v) => v.ruleId == 'cdc/logic-before-sync');
      expect(v.location.line, 15);
      expect(v.raw[MergeKey.rawKey], 'crossing/reg:sync2.s1');
    });

    test('case 2: both instances of sync2 key their crossing on sync2.s1, '
        'once each', () async {
      final found = await crossings('inst_twice');
      final keyed = <Violation>[
        for (final v in found)
          if (v.raw[MergeKey.rawKey] == 'crossing/reg:sync2.s1') v,
      ];
      // One crossing per instance, `fa` into u_x and `fb` into u_y: two
      // findings, one key.
      expect(found, hasLength(2));
      expect(keyed, hasLength(2));
      expect(
        <String?>{for (final v in keyed) v.raw['path'] as String?},
        <String?>{'fa', 'fb'},
      );
    });

    test('case 3: a parameterised copy of syncw keys on its exact Yosys '
        'module name', () async {
      final found = await crossings('inst_param');
      // One crossing per bit of `s1` (`fa` into bit 0, `fb` into bit 1),
      // each keyed on that bit of the copy Yosys names for W=2.
      const module = r"$paramod\syncw\W=s32'00000000000000000000000000000010";
      expect(found, hasLength(2));
      expect(
        <String?>{for (final v in found) v.raw[MergeKey.rawKey] as String?},
        <String?>{'crossing/reg:$module.s1[0]', 'crossing/reg:$module.s1[1]'},
      );
    });
  });

  group('CdcEngine.registerMergeKey', () {
    const scopes = <String, String>{
      'u_go1': 'sync2',
      'u_top': 'wrap',
      'u_top.u_in': 'sync2',
      'u_p': r"$paramod\syncw\W=s32'00000000000000000000000000000010",
      'u_h': r'$paramod$1234abcd\fifo',
      'u_a': r'$abstract\fifo',
      'u_e': r'\esc.aped',
    };

    String? key(String? destName, {String? module = 'top'}) =>
        CdcEngine.registerMergeKey(
          'crossing',
          module,
          destName,
          instanceModules: scopes,
        );

    test('a register of the top module keeps the top module', () {
      expect(key('q'), 'crossing/reg:top.q');
      expect(key('q[2]'), 'crossing/reg:top.q[2]');
    });

    test('a register inside an instance is named by its module', () {
      expect(key('u_go1.s1'), 'crossing/reg:sync2.s1');
      expect(key('u_go1.s1[0]'), 'crossing/reg:sync2.s1[0]');
    });

    test('the deepest instance on the path decides', () {
      expect(key('u_top.u_in.s1'), 'crossing/reg:sync2.s1');
      expect(key('u_top.r'), 'crossing/reg:wrap.r');
    });

    test(r'a $paramod\ copy keeps its exact Yosys name', () {
      expect(
        key('u_p.s1[1]'),
        r"crossing/reg:$paramod\syncw\W=s32'00000000000000000000000000000010"
        '.s1[1]',
      );
    });

    test('a module name no translation was tested for keeps no key', () {
      expect(key('u_h.s1'), isNull);
      expect(key('u_a.s1'), isNull);
      expect(key('u_e.s1'), isNull);
    });

    test('a path whose prefix is no instance keeps the old key', () {
      // A generate block of the top module, or a netlist without
      // `$scopeinfo` cells: the path is kept, and matches nothing checkrtl
      // writes, so the findings stay two rows rather than merge wrongly.
      expect(key('g_blk.r'), 'crossing/reg:top.g_blk.r');
      expect(
        CdcEngine.registerMergeKey('crossing', 'top', 'u_go1.s1'),
        'crossing/reg:top.u_go1.s1',
      );
    });

    test('a missing name keeps no key', () {
      expect(key(null), isNull);
      expect(key('q', module: null), isNull);
    });

    // Mutation proof (standing rule 8): the oracles, written from what
    // checkrtl writes for each module form, hold for the real module test
    // and fail for each deliberately broken one.
    List<String> oracleFailures(bool Function(String module) keyable) {
      String? k(String destName) => CdcEngine.registerMergeKey(
        'crossing',
        'top',
        destName,
        instanceModules: scopes,
        keyable: keyable,
      );
      return <String>[
        if (k('u_go1.s1') != 'crossing/reg:sync2.s1') 'plain module',
        if (k('u_p.s1') !=
            r"crossing/reg:$paramod\syncw\W=s32'00000000000000000000000000000010"
                '.s1')
          r'$paramod\ copy',
        if (k('u_h.s1') != null) r'hashed $paramod',
        if (k('u_a.s1') != null) r'$abstract',
        if (k('u_e.s1') != null) 'escaped name',
      ];
    }

    test('mutation proof: the real module test passes every oracle', () {
      expect(oracleFailures(CdcEngine.isKeyableModule), isEmpty);
    });

    test('mutation proof: keying every module fails the oracles', () {
      expect(oracleFailures((_) => true), isNotEmpty);
    });

    test(r'mutation proof: keying no $paramod copy fails the oracles', () {
      expect(
        oracleFailures((m) => RegExp(r'^[A-Za-z_]\w*$').hasMatch(m)),
        <String>[r'$paramod\ copy'],
      );
    });

    test(r'mutation proof: keying every $-name fails the oracles', () {
      expect(
        oracleFailures(
          (m) => RegExp(r'^[A-Za-z_]\w*$').hasMatch(m) || m.startsWith(r'$'),
        ),
        <String>[r'hashed $paramod', r'$abstract'],
      );
    });
  });

  group('CdcNetlistReader', () {
    test(r'keeps the module of each $scopeinfo cell and its TYPE', () {
      final model = const CdcNetlistReader().readString(
        _netlist('inst_twice'),
        topModule: 'inst_twice',
      );
      final cells = model.modules['inst_twice']!.cells;
      final ux = cells['u_x']!;
      expect(ux.type, r'$scopeinfo');
      expect(ux.attributes['module'], 'sync2');
      expect(ux.parameters['TYPE'], 'module');
      expect(
        CdcEngine.instanceModulesOf(model.modules['inst_twice']!),
        <String, String>{'u_x': 'sync2', 'u_y': 'sync2'},
      );
    });

    test(r'keeps no hdlname or module on cells that are not $scopeinfo', () {
      final model = const CdcNetlistReader().readString(
        _netlist('inst_once'),
        topModule: 'inst_once',
      );
      for (final cell in model.modules['inst_once']!.cells.values) {
        if (cell.type == r'$scopeinfo') continue;
        expect(cell.attributes.keys, everyElement('src'), reason: cell.name);
        expect(cell.parameters.keys, isNot(contains('TYPE')));
      }
    });
  });
}
