// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// The checkrtl engine against the real plugin, end to end: the engine on its
// own, and the headless run with the CDC engine beside it, where the
// crossing both report is one finding.
//
// Needs a checkrtl plugin and the Yosys it was built for:
//
//   LINTCRUX_CHECKRTL_PLUGIN   the plugin file (tool/build_checkrtl_plugin.sh)
//   LINTCRUX_CHECKRTL_YOSYS    that Yosys; else OSS_CAD_SUITE/bin/yosys; else
//                              the `yosys` on PATH
//
// Without a plugin every test skips; LINTCRUX_CHECKRTL_REQUIRED=1 turns that
// into a failure, which the CI job that builds the plugin sets, so a green
// run there is never an unrun one. Tagged `oss-cad-live`: the default CI
// test job excludes the tag, as it does the other tests that need the OSS
// CAD Suite.
//
// Expected answers come from the RTL (each case's comment in the fixture
// files says what the design does), never from this engine's output.

@Tags(<String>['oss-cad-live'])
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/core/cli/cli_args.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_engine.dart';
import 'package:lintcrux/services/engines/default_engine_registry.dart';
import 'package:lintcrux/services/headless/headless_run_result.dart';
import 'package:lintcrux/services/headless/headless_runner.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

final String _fixtures = p.absolute('test', 'fixtures', 'checkrtl');

bool get _required => Platform.environment['LINTCRUX_CHECKRTL_REQUIRED'] == '1';

String? get _plugin {
  final v = Platform.environment['LINTCRUX_CHECKRTL_PLUGIN'];
  return v != null && v.isNotEmpty && File(v).existsSync() ? v : null;
}

String get _yosys {
  final explicit = Platform.environment['LINTCRUX_CHECKRTL_YOSYS'];
  if (explicit != null && explicit.isNotEmpty) return explicit;
  final suite = Platform.environment['OSS_CAD_SUITE'];
  if (suite != null && suite.isNotEmpty) return p.join(suite, 'bin', 'yosys');
  return 'yosys';
}

/// The skip reason, or null when the plugin is there. With
/// LINTCRUX_CHECKRTL_REQUIRED=1 a missing plugin fails instead.
String? _skip() {
  if (_plugin != null) return null;
  if (_required) {
    fail(
      'LINTCRUX_CHECKRTL_REQUIRED=1 but LINTCRUX_CHECKRTL_PLUGIN names no '
      'plugin file',
    );
  }
  return 'no checkrtl plugin (set LINTCRUX_CHECKRTL_PLUGIN)';
}

late Directory _work;

/// [names] copied into a fresh project directory, as absolute paths.
List<String> _copy(List<String> names) => <String>[
  for (final n in names)
    File(p.join(_fixtures, n)).copySync(p.join(_work.path, n)).path,
];

LintRunRequest _request(List<String> sources, String top) => LintRunRequest(
  sourceFiles: sources,
  binary: EngineBinaryConfig(source: EngineBinarySource.custom, path: _plugin),
  hostBinary: EngineBinaryConfig(
    source: EngineBinarySource.custom,
    path: _yosys,
  ),
  language: HdlLanguage.verilog,
  topModule: top,
  projectRoot: _work.path,
);

void main() {
  setUp(() {
    _work = Directory.systemTemp.createTempSync('checkrtl_live_');
  });
  tearDown(() => _work.deleteSync(recursive: true));

  test('the probe runs the plugin on a two-flop design', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final result = await CheckrtlEngine().probe(
      plugin: _plugin!,
      yosysBinary: EngineBinaryConfig(
        source: EngineBinarySource.custom,
        path: _yosys,
      ),
    );
    expect(result.failure, isNull);
    expect(result.ok, isTrue);
    expect(result.yosysVersion, startsWith('Yosys '));
  });

  test('a temp directory and a project whose paths have a space', () async {
    // As under C:\Users\First Last\ on Windows: the scratch directory is
    // under the profile, and so is the project.
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final profile = Directory(p.join(_work.path, 'First Last'))..createSync();
    final temp = Directory(p.join(profile.path, 'Temp'))..createSync();
    final project = Directory(p.join(profile.path, 'project'))..createSync();
    final source = File(
      p.join(_fixtures, 'cdc_two_flop.v'),
    ).copySync(p.join(project.path, 'cdc_two_flop.v')).path;
    final engine = CheckrtlEngine(tempDirectory: temp);
    final yosys = EngineBinaryConfig(
      source: EngineBinarySource.custom,
      path: _yosys,
    );

    final probe = await engine.probe(plugin: _plugin!, yosysBinary: yosys);
    expect(probe.failure, isNull);
    expect(probe.ok, isTrue);

    final out = await engine
        .run(
          LintRunRequest(
            sourceFiles: <String>[source],
            binary: EngineBinaryConfig(
              source: EngineBinarySource.custom,
              path: _plugin,
            ),
            hostBinary: yosys,
            language: HdlLanguage.verilog,
            topModule: 'cdc_two_flop',
            projectRoot: project.path,
          ),
        )
        .toList();
    final v = out.singleWhere((v) => v.ruleId == 'checkrtl/cdc');
    expect(v.location.file, source);
    expect(v.location.line, 14);
    expect(out.last.ruleId, 'checkrtl/summary');
  });

  test('a temp directory with a space and a project outside it, read with '
      'yosys-slang', () async {
    // A project on another drive than the temp directory: no relative path
    // reaches the scratch files without the space.
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final temp = Directory(p.join(_work.path, 'First Last'))..createSync();
    final project = Directory(p.join(_work.path, 'project'))..createSync();
    final source = File(
      p.join(_fixtures, 'cdc_two_flop.v'),
    ).copySync(p.join(project.path, 'cdc_two_flop.sv')).path;
    final out = await CheckrtlEngine(tempDirectory: temp)
        .run(
          LintRunRequest(
            sourceFiles: <String>[source],
            sourceLanguages: <String, HdlLanguage>{
              source: HdlLanguage.systemVerilog,
            },
            binary: EngineBinaryConfig(
              source: EngineBinarySource.custom,
              path: _plugin,
            ),
            hostBinary: EngineBinaryConfig(
              source: EngineBinarySource.custom,
              path: _yosys,
            ),
            language: HdlLanguage.systemVerilog,
            topModule: 'cdc_two_flop',
            projectRoot: project.path,
          ),
        )
        .toList();
    expect(out.where((v) => v.isAnalysisFailure), isEmpty);
    final v = out.singleWhere((v) => v.ruleId == 'checkrtl/cdc');
    expect(v.location.file, source);
    expect(v.location.line, 14);
    expect(temp.listSync(), isEmpty);
  });

  test('an argument checkrtl refuses is a bad option, not the RTL', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final sources = _copy(<String>['cdc_two_flop.v']);
    // checkrtl takes 0 or 1 after -testmode <pin>=.
    final out = await CheckrtlEngine(
      argumentHook: (_) => const <String>['-testmode', 'd=2'],
    ).run(_request(sources, 'cdc_two_flop')).toList();
    expect(out.single.ruleId, 'checkrtl/bad-option');
    expect(out.single.isAnalysisFailure, isTrue);
    expect(out.single.message, contains('checkrtl -testmode d=2'));
  });

  test('a one-flop crossing is one cdc error on the capturing block', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final sources = _copy(<String>['cdc_two_flop.v']);
    final out = await CheckrtlEngine()
        .run(_request(sources, 'cdc_two_flop'))
        .toList();
    final findings = out.where((v) => v.ruleId != 'checkrtl/summary').toList();
    expect(findings, hasLength(1));
    final v = findings.single;
    expect(v.ruleId, 'checkrtl/cdc');
    expect(v.severity, Severity.error);
    // `always @(posedge clk_b) q <= a_q;` is line 14 of the fixture.
    expect(v.location.file, sources.single);
    expect(v.location.line, 14);
    expect(v.raw[MergeKey.rawKey], 'crossing/reg:cdc_two_flop.q');
    expect(out.last.ruleId, 'checkrtl/summary');
  });

  test('every case of clocks_mix.v', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final sources = _copy(<String>['clocks_mix.v']);
    final out = await CheckrtlEngine()
        .run(_request(sources, 'clocks_mix'))
        .toList();
    final kinds = <String>{
      for (final v in out)
        if (v.ruleId != 'checkrtl/summary')
          '${v.ruleId}:${v.raw['checkrtl.kind']}',
    };
    // Cases 1 to 6 of the fixture, in the RTL's words.
    expect(
      kinds,
      containsAll(<String>[
        'checkrtl/cdc:not_held', // 1: data not held under the enable
        'checkrtl/cdc:logic', // 2: logic before the capture
        'checkrtl/reconv:reconvergence', // 3: two flags combined
        'checkrtl/cdcdup:duplicate', // 4: one flag synchronized twice
        'checkrtl/rstglitch:computed', // 5: reset from two registers
        'checkrtl/cdc:qualified', // 6: held data, synchronized request
      ]),
    );
    final qualified = out.singleWhere(
      (v) => v.raw['checkrtl.kind'] == 'qualified',
    );
    expect(qualified.severity, Severity.warning);
  });

  test('a source the reader cannot parse is an analysis failure', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final out = await CheckrtlEngine()
        .run(_request(_copy(<String>['syntax_error.v']), 'syntax_error'))
        .toList();
    expect(out.single.ruleId, 'checkrtl/elaboration-failed');
    expect(out.single.raw[Violation.analysisFailedKey], isTrue);
  });

  test('held test pins reach checkrtl as -testmode: the test bypass of the '
      'reset synchronizer stops being reported', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final source = _copy(<String>['arst_extra.sv']).single;
    LintRunRequest request({Map<String, int> held = const <String, int>{}}) =>
        LintRunRequest(
          sourceFiles: <String>[source],
          binary: EngineBinaryConfig(
            source: EngineBinarySource.custom,
            path: _plugin,
          ),
          hostBinary: EngineBinaryConfig(
            source: EngineBinarySource.custom,
            path: _yosys,
          ),
          language: HdlLanguage.systemVerilog,
          topModule: 'arst_extra',
          projectRoot: _work.path,
          testModePins: held,
        );
    Set<String> resets(List<Violation> out) => <String>{
      for (final v in out)
        if (v.ruleId == 'checkrtl/rstglitch')
          '${v.raw['checkrtl.kind']}@${v.location.line}',
    };
    // Case 3 (line 24) is cleared from one register and the port test_mode;
    // case 4 (line 30) is set from two registers.
    final free = await CheckrtlEngine().run(request()).toList();
    expect(resets(free), <String>{'gated@24', 'computed@30'});
    final held = await CheckrtlEngine()
        .run(request(held: const <String, int>{'test_mode': 0}))
        .toList();
    expect(resets(held), <String>{'computed@30'});
  });

  test(
    'headless: cdc and checkrtl report each reset from logic once',
    () async {
      final skip = _skip();
      if (skip != null) {
        markTestSkipped(skip);
        return;
      }
      final source = _copy(<String>['arst_extra.sv']).single;
      final result = await HeadlessRunner(registry: defaultEngineRegistry())
          .run(
            CliArgs(
              paths: <String>[source],
              topModule: 'arst_extra',
              engineIds: const <String>['cdc', 'checkrtl'],
              engineBinaryPaths: <String, String>{
                'yosys': _yosys,
                'checkrtl': _plugin!,
              },
            ),
          );
      expect(result.problems, isEmpty);
      for (final bit in <String>['q[0]', 'q[1]']) {
        final rows = result.violations
            .where((v) => MergeKey.of(v) == 'reset/reg:arst_extra.$bit')
            .toList();
        expect(rows, hasLength(1), reason: bit);
        expect(rows.single.engineId, 'cdc');
        expect(rows.single.ruleId, 'cdc/async-reset-from-logic');
        expect(rows.single.raw[FindingMerge.alsoReportedByKey], <String>[
          'checkrtl',
        ]);
      }
    },
  );

  test('headless: checkrtl receives the project SDC, and an unconstrained '
      'clock both engines report shows once', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    // The i60 clock fixture of the constraints engine: clk_c, mii_clk and
    // nclk are clocks of the design that i60_clocks.sdc does not declare
    // (the RTL's k1, k2 and k3), and clk_ghost names nothing (k5).
    final clocks = p.absolute('test', 'fixtures', 'constraints_clocks');
    String copy(String name) =>
        File(p.join(clocks, name)).copySync(p.join(_work.path, name)).path;
    final sources = <String>[copy('xilinx_bb.v'), copy('i60_clocks.sv')];
    final sdc = copy('i60_clocks.sdc');
    final result = await HeadlessRunner(registry: defaultEngineRegistry()).run(
      CliArgs(
        paths: sources,
        topModule: 'i60_clocks',
        engineIds: const <String>['constraints', 'checkrtl'],
        constraintFiles: <String>[sdc],
        engineBinaryPaths: <String, String>{
          'yosys': _yosys,
          'checkrtl': _plugin!,
        },
      ),
    );
    expect(result.problems, isEmpty);
    // checkrtl's constraint rule ran: it ran only because -sdc reached it.
    final summary = result.violations.singleWhere(
      (v) => v.ruleId == 'checkrtl/summary',
    );
    expect(summary.raw['rules'], contains('sdc'));
    expect(
      result.violations.where(
        (v) =>
            v.ruleId == 'checkrtl/sdc' && v.raw['checkrtl.kind'] == 'no_object',
      ),
      hasLength(1),
      reason: 'clk_ghost is on line 4 of the SDC checkrtl was given',
    );
    for (final net in <String>['clk_c', 'mii_clk', 'nclk']) {
      final merged = result.violations
          .where((v) => MergeKey.of(v) == 'unconstrained/clock:$net')
          .toList();
      expect(merged, hasLength(1), reason: net);
      expect(merged.single.engineId, 'constraints', reason: net);
      expect(
        merged.single.raw[FindingMerge.alsoReportedByKey],
        <String>['checkrtl'],
        reason: net,
      );
    }
  });

  test('headless: cdc and checkrtl report the crossing into q once', () async {
    final skip = _skip();
    if (skip != null) {
      markTestSkipped(skip);
      return;
    }
    final source = _copy(<String>['cdc_two_flop.v']).single;
    final result = await HeadlessRunner(registry: defaultEngineRegistry()).run(
      CliArgs(
        paths: <String>[source],
        topModule: 'cdc_two_flop',
        engineIds: const <String>['cdc', 'checkrtl'],
        engineBinaryPaths: <String, String>{
          'yosys': _yosys,
          'checkrtl': _plugin!,
        },
      ),
    );
    expect(result.problems, isEmpty);
    final crossings = result.violations
        .where((v) => MergeKey.of(v) == 'crossing/reg:cdc_two_flop.q')
        .toList();
    expect(crossings, hasLength(1));
    final merged = crossings.single;
    expect(merged.engineId, 'cdc');
    expect(merged.raw[FindingMerge.alsoReportedByKey], <String>['checkrtl']);
    // checkrtl grades the crossing an error, CDC a warning: the merge keeps
    // the more severe.
    expect(merged.severity, Severity.error);
  });

  group('headless: a crossing captured inside an instance', () {
    // cdc_instances.v (test/fixtures/verilog/cdc, PROVENANCE.md): each top
    // sends one clk_a register through a gate into a synchronizer instance in
    // clk_b, so the register that captures it is `s1` of the instantiated
    // module, not a register of the top.
    Future<HeadlessRunResult> run(String top) async {
      final source = File(
        p.absolute('test', 'fixtures', 'verilog', 'cdc', 'cdc_instances.v'),
      ).copySync(p.join(_work.path, 'cdc_instances.v')).path;
      final result = await HeadlessRunner(registry: defaultEngineRegistry())
          .run(
            CliArgs(
              paths: <String>[source],
              topModule: top,
              engineIds: const <String>['cdc', 'checkrtl'],
              engineBinaryPaths: <String, String>{
                'yosys': _yosys,
                'checkrtl': _plugin!,
              },
            ),
          );
      expect(result.problems, isEmpty);
      return result;
    }

    List<Violation> crossingRows(HeadlessRunResult result) => <Violation>[
      for (final v in result.violations)
        if (v.ruleId == 'checkrtl/cdc' || v.raw['dst_register'] != null) v,
    ];

    test('case 1: the crossing into sync2.s1 through u_go1 shows once, cdc '
        'kept, naming checkrtl', () async {
      final skip = _skip();
      if (skip != null) {
        markTestSkipped(skip);
        return;
      }
      final rows = crossingRows(await run('inst_once'));
      expect(rows, hasLength(1), reason: '${rows.map((v) => v.ruleId)}');
      final merged = rows.single;
      expect(merged.engineId, 'cdc');
      expect(MergeKey.of(merged), 'crossing/reg:sync2.s1');
      expect(merged.raw[FindingMerge.alsoReportedByKey], <String>['checkrtl']);
      expect(merged.severity, Severity.error);
    });

    test('case 2: sync2 instantiated twice: both CDC findings merge with '
        'checkrtl, and no checkrtl crossing row is left', () async {
      final skip = _skip();
      if (skip != null) {
        markTestSkipped(skip);
        return;
      }
      final rows = crossingRows(await run('inst_twice'));
      // One crossing per instance (`fa` into u_x, `fb` into u_y).
      expect(rows, hasLength(2), reason: '${rows.map((v) => v.ruleId)}');
      for (final v in rows) {
        expect(v.engineId, 'cdc');
        expect(MergeKey.of(v), 'crossing/reg:sync2.s1');
        expect(v.raw[FindingMerge.alsoReportedByKey], <String>['checkrtl']);
      }
    });

    test(r'case 3: a $paramod copy merges by its exact Yosys name, bit by '
        'bit', () async {
      final skip = _skip();
      if (skip != null) {
        markTestSkipped(skip);
        return;
      }
      final rows = crossingRows(await run('inst_param'));
      // `fa` into bit 0 and `fb` into bit 1 of `s1` in syncw with W=2.
      const module = r"$paramod\syncw\W=s32'00000000000000000000000000000010";
      expect(rows, hasLength(2), reason: '${rows.map((v) => v.ruleId)}');
      expect(
        <String?>{for (final v in rows) MergeKey.of(v)},
        <String?>{
          'crossing/reg:$module.s1[0]',
          'crossing/reg:$module.s1[1]',
        },
      );
      for (final v in rows) {
        expect(v.engineId, 'cdc');
        expect(v.raw[FindingMerge.alsoReportedByKey], <String>['checkrtl']);
      }
    });
  });
}
