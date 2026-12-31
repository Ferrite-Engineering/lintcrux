// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// cdc/async-reset-from-logic: a flop whose asynchronous set, reset or clear
// is driven through logic rather than straight by a flop or a port.
//
// The engine runs over Yosys's own netlists of arst_combo.sv and
// arst_extra.sv (test/fixtures/verilog/cdc/, PROVENANCE.md), both frontends,
// so nothing here needs Yosys. The expected answers are the RTL's, in
// PROVENANCE.md: each case's comment says what drives the pin, and the line
// is the `always_ff` that writes the flop.
//
// The last group is the mutation proof of the decision code
// (AsyncConeEvaluator, standing rule 8): oracles derived from the RTL by
// hand, kept by the real evaluator and broken by each deliberately wrong one.

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:crux_yosys/crux_yosys.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/cdc/cdc_async_cone.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

const _fixture = 'test/fixtures/verilog/cdc';
const _rule = 'cdc/async-reset-from-logic';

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
        stdout: 'Yosys 0.70',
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

/// Builds the evaluator a mutation-proof oracle runs.
typedef _Factory =
    AsyncConeEvaluator Function(Module module, Map<int, bool> held);

/// The module [name] of the recorded netlist [name].[frontend].json, buffers
/// merged as the analysis merges them.
Module _module(String name, String frontend) {
  final model = const CdcNetlistReader().readString(
    File(p.join(_fixture, '$name.$frontend.json')).readAsStringSync(),
    topModule: name,
  );
  return CdcDomainAnalysis.withoutBuffers(model.modules[name]!);
}

void main() {
  late Directory temp;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('cdc-arst-');
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  Future<List<Violation>> run(
    String name,
    String frontend, {
    Map<String, int> testModePins = const <String, int>{},
    List<String> constraintFiles = const <String>[],
  }) async {
    final source = File(
      p.join(_fixture, '$name.sv'),
    ).copySync(p.join(temp.path, '$name.sv')).path;
    final json = File(
      p.join(_fixture, '$name.$frontend.json'),
    ).readAsStringSync();
    final violations =
        await CdcEngine(
              processRunner: _RecordedYosys(json),
              tempDirectory: temp,
            )
            .run(
              LintRunRequest(
                sourceFiles: <String>[source],
                binary: const EngineBinaryConfig.system(),
                language: HdlLanguage.systemVerilog,
                topModule: name,
                projectRoot: temp.path,
                testModePins: testModePins,
                constraintFiles: constraintFiles,
              ),
            )
            .toList();
    final failures = violations.where((v) => v.isAnalysisFailure).toList();
    expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
    return violations;
  }

  Set<(String, int)> findings(List<Violation> violations) => <(String, int)>{
    for (final v in violations)
      if (v.severity == Severity.error || v.severity == Severity.warning)
        (v.ruleId, v.location.line),
  };

  Violation at(List<Violation> violations, int line) => violations.singleWhere(
    (v) => v.ruleId == _rule && v.location.line == line,
  );

  for (final frontend in <String>['yosys', 'slang']) {
    group('recorded $frontend netlist', () {
      test('arst_combo: case 0 silent, cases 1 and 2 reported', () async {
        final violations = await run('arst_combo', frontend);
        expect(findings(violations), <(String, int)>{(_rule, 26), (_rule, 32)});
      });

      test('case 1 names clr1_n and its inputs fa and fb', () async {
        final v = at(await run('arst_combo', frontend), 26);
        expect(v.severity, Severity.warning);
        expect(v.message, contains('`clr1_n`'));
        expect(v.message, contains('computed from `fa` and `fb`'));
        expect(v.message, contains('asynchronous reset of the flop `q[1]`'));
        expect(v.raw['net'], 'clr1_n');
        expect(v.raw['sources'], <String>['fa', 'fb']);
        expect(v.raw[MergeKey.rawKey], 'reset/reg:arst_combo.q[1]');
      });

      test('case 2 names clr2_n, the synchronizer and fa', () async {
        final v = at(await run('arst_combo', frontend), 32);
        expect(v.raw['net'], 'clr2_n');
        // rst_n_sync is rs[1]: the flop that drives it is named.
        expect(v.raw['sources'], <String>['fa', 'rs[1]']);
        expect(v.raw[MergeKey.rawKey], 'reset/reg:arst_combo.q[2]');
      });

      test('arst_extra: cases 3 and 4 reported, case 5 silent', () async {
        final violations = await run('arst_extra', frontend);
        expect(findings(violations), <(String, int)>{(_rule, 24), (_rule, 30)});
        final set = at(violations, 30);
        expect(set.message, contains('asynchronous set of the flop `q[1]`'));
        expect(set.message, contains('sets the flop'));
        expect(set.raw['role'], 'set');
        expect(set.raw['sources'], <String>['fa', 'fb']);
        final clear = at(violations, 24);
        expect(clear.raw['net'], 'clr3_n');
        expect(clear.raw['sources'], <String>['rs[1]', 'test_mode']);
      });

      test('case 3 is silent with test_mode held at 0 or at 1', () async {
        for (final value in <int>[0, 1]) {
          final violations = await run(
            'arst_extra',
            frontend,
            testModePins: <String, int>{'test_mode': value},
          );
          expect(findings(violations), <(String, int)>{
            (_rule, 30),
          }, reason: 'test_mode=$value');
          final summary = violations.singleWhere(
            (v) => v.ruleId == 'cdc/summary',
          );
          expect(
            summary.message,
            contains('Test pins held: test_mode=$value.'),
          );
          expect(summary.raw['held_pins'], <String, int>{'test_mode': value});
        }
      });

      test('an SDC set_case_analysis on the port holds it too', () async {
        final sdc = File(
          p.join(_fixture, 'arst_extra_held.sdc'),
        ).copySync(p.join(temp.path, 'arst_extra_held.sdc')).path;
        final violations = await run(
          'arst_extra',
          frontend,
          constraintFiles: <String>[sdc],
        );
        expect(findings(violations), <(String, int)>{(_rule, 30)});
      });

      test('a held pin that is not a port is said, not dropped', () async {
        final violations = await run(
          'arst_extra',
          frontend,
          testModePins: <String, int>{'scan_en': 1},
        );
        expect(findings(violations), <(String, int)>{(_rule, 24), (_rule, 30)});
        expect(
          violations.where(
            (v) =>
                v.ruleId == 'cdc/analysis-note' &&
                v.message.contains('`scan_en` is not an input port'),
          ),
          hasLength(1),
        );
      });
    });
  }

  group('AsyncConeEvaluator', () {
    // Net bits: 2 = a, 3 = b, 4 = t (inputs); the cells' outputs from 10.
    Module module(List<Cell> cells) => Module(
      name: 'm',
      attributes: const <String, String>{},
      ports: const <String, Port>{
        'a': Port(name: 'a', direction: PortDirection.input, bits: [NetBit(2)]),
        'b': Port(name: 'b', direction: PortDirection.input, bits: [NetBit(3)]),
        't': Port(name: 't', direction: PortDirection.input, bits: [NetBit(4)]),
      },
      cells: <String, Cell>{for (final c in cells) c.name: c},
      nets: const <String, Net>{},
    );
    // Connections by net bit number.
    Cell cell(String name, String type, Map<String, List<int>> c) => Cell(
      name: name,
      type: type,
      parameters: const <String, String>{},
      attributes: const <String, String>{},
      portDirections: const <String, PortDirection>{},
      connections: <String, List<BitRef>>{
        for (final e in c.entries)
          e.key: <BitRef>[for (final b in e.value) NetBit(b)],
      },
    );
    AsyncConeValue eval(
      List<Cell> cells,
      int bit, {
      Map<int, bool> held = const <int, bool>{},
    }) => AsyncConeEvaluator(
      module(cells),
      heldBits: held,
      combinationalCells: CdcDomainAnalysis.combinationalCells,
    ).evaluate(NetBit(bit));

    test('an inverter and a buffer cannot glitch', () {
      final v = eval(<Cell>[
        cell('n', r'$not', {
          'A': [2],
          'Y': [10],
        }),
        cell('p', r'$pos', {
          'A': [10],
          'Y': [11],
        }),
      ], 11);
      expect(v.canGlitch, isFalse);
      expect(v.leaves, <int>{2});
    });

    test('a & ~a glitches: two changing inputs from one source', () {
      final v = eval(<Cell>[
        cell('n', r'$not', {
          'A': [2],
          'Y': [10],
        }),
        cell('x', r'$and', {
          'A': [2],
          'B': [10],
          'Y': [11],
        }),
      ], 11);
      expect(v.canGlitch, isTrue);
      expect(v.leaves, <int>{2});
    });

    test('a & a reads one bit twice and does not glitch', () {
      final v = eval(<Cell>[
        cell('x', r'$and', {
          'A': [2],
          'B': [2],
          'Y': [10],
        }),
      ], 10);
      expect(v.canGlitch, isFalse);
    });

    test('a held 0 into an AND makes it constant, whatever feeds it', () {
      final cells = <Cell>[
        cell('ab', r'$and', {
          'A': [2],
          'B': [3],
          'Y': [10],
        }),
        cell('g', r'$and', {
          'A': [10],
          'B': [4],
          'Y': [11],
        }),
      ];
      expect(eval(cells, 11).canGlitch, isTrue);
      final held = eval(cells, 11, held: <int, bool>{4: false});
      expect(held.isConstant, isTrue);
      expect(held.value, isFalse);
    });

    test('a held 1 into an OR is constant; a held 0 leaves a buffer', () {
      final cells = <Cell>[
        cell('o', r'$or', {
          'A': [2],
          'B': [4],
          'Y': [10],
        }),
      ];
      expect(eval(cells, 10).canGlitch, isTrue);
      expect(eval(cells, 10, held: {4: true}).isConstant, isTrue);
      final buffer = eval(cells, 10, held: {4: false});
      expect(buffer.canGlitch, isFalse);
      expect(buffer.leaves, <int>{2});
    });

    test('a multiplexer with a held select is the input it selects', () {
      final cells = <Cell>[
        cell('ab', r'$and', {
          'A': [2],
          'B': [3],
          'Y': [10],
        }),
        // Y = S ? B : A: B is the AND, A the port a.
        cell('m', r'$mux', {
          'A': [2],
          'B': [10],
          'S': [4],
          'Y': [11],
        }),
      ];
      expect(eval(cells, 11).canGlitch, isTrue);
      expect(eval(cells, 11, held: {4: false}).canGlitch, isFalse);
      expect(eval(cells, 11, held: {4: true}).canGlitch, isTrue);
    });

    test('a combinational loop is logic, not an inverter', () {
      final v = eval(<Cell>[
        cell('n', r'$not', {
          'A': [11],
          'Y': [10],
        }),
        cell('m', r'$not', {
          'A': [10],
          'Y': [11],
        }),
      ], 10);
      expect(v.canGlitch, isTrue);
    });

    test('a cone past the bound is reported, never cleared', () {
      // A chain of 300 inverters, deeper than the walk goes.
      final cells = <Cell>[
        for (var i = 0; i < 300; i++)
          cell('n$i', r'$not', {
            'A': [if (i == 0) 2 else 100 + i - 1],
            'Y': [100 + i],
          }),
      ];
      final v = eval(cells, 399);
      expect(v.canGlitch, isTrue);
      expect(v.truncated, isTrue);
    });
  });

  group('mutation proof', () {
    // For each recorded netlist, the flop (its Q net bit's name) and whether
    // its asynchronous pin is driven by logic that can glitch, from the
    // case comments in the RTL; `held` holds test_mode at 0.
    const expected = <(String, bool, Map<String, bool>)>[
      (
        'arst_combo',
        false,
        <String, bool>{
          'q[0]': false, // 0: the synchronizer flop itself
          'q[1]': true, // 1: ~(fa & fb)
          'q[2]': true, // 2: rst_n_sync & ~fa
          'rs': false, // the synchronizer: the port arst_n
        },
      ),
      (
        'arst_extra',
        false,
        <String, bool>{
          'q[0]': true, // 3: rst_n_sync | test_mode
          'q[1]': true, // 4: fa & fb
          'q[2]': false, // 5: ~rst_n_sync
          'rs': false,
        },
      ),
      (
        'arst_extra',
        true,
        <String, bool>{
          'q[0]': false, // 3 with test_mode held: rst_n_sync alone
          'q[1]': true,
          'q[2]': false,
          'rs': false,
        },
      ),
    ];

    List<String> oracle(_Factory factory) {
      final problems = <String>[];
      for (final frontend in <String>['yosys', 'slang']) {
        for (final (name, hold, flops) in expected) {
          final m = _module(name, frontend);
          final held = <int, bool>{
            if (hold)
              for (final b in m.ports['test_mode']!.bits)
                if (b is NetBit) b.netId: false,
          };
          final evaluator = factory(m, held);
          final seen = <String, bool>{};
          for (final cell in m.cells.values) {
            for (final pin in CdcDomainAnalysis.asyncPinsOf(cell.type)) {
              final q = cell.connections['Q']!;
              final qBits = <int>{
                for (final b in q)
                  if (b is NetBit) b.netId,
              };
              final net = m.nets.entries.firstWhere(
                (e) =>
                    !e.key.startsWith(r'$') &&
                    e.value.bits.any(
                      (b) => b is NetBit && qBits.contains(b.netId),
                    ),
              );
              final positions = <int>[
                for (var i = 0; i < net.value.bits.length; i++)
                  if (net.value.bits[i] case NetBit(
                    :final netId,
                  ) when qBits.contains(netId))
                    i,
              ];
              final label = positions.length == net.value.bits.length
                  ? net.key
                  : '${net.key}[${positions.single}]';
              seen[label] = cell.connections[pin]!.any(
                (b) => evaluator.evaluate(b).canGlitch,
              );
            }
          }
          for (final MapEntry(key: flop, value: want) in flops.entries) {
            if (seen[flop] != want) {
              problems.add(
                '$name.$frontend${hold ? ' held' : ''} $flop: expected '
                '${want ? 'logic' : 'no logic'}, got ${seen[flop]}',
              );
            }
          }
        }
      }
      return problems;
    }

    AsyncConeEvaluator real(Module m, Map<int, bool> held) =>
        AsyncConeEvaluator(
          m,
          heldBits: held,
          combinationalCells: CdcDomainAnalysis.combinationalCells,
        );

    test('the real evaluator keeps every oracle', () {
      expect(oracle(real), isEmpty);
    });

    test('an inverter counted as logic (threshold 1) is caught', () {
      expect(
        oracle(
          (m, held) => AsyncConeEvaluator(
            m,
            heldBits: held,
            combinationalCells: CdcDomainAnalysis.combinationalCells,
            glitchThreshold: 1,
          ),
        ),
        isNotEmpty,
      );
    });

    test('a two-input gate let through (threshold 3) is caught', () {
      expect(
        oracle(
          (m, held) => AsyncConeEvaluator(
            m,
            heldBits: held,
            combinationalCells: CdcDomainAnalysis.combinationalCells,
            glitchThreshold: 3,
          ),
        ),
        isNotEmpty,
      );
    });

    test('a held pin ignored is caught', () {
      expect(oracle((m, _) => real(m, const <int, bool>{})), isNotEmpty);
    });

    test('no cell walked through (every gate a leaf) is caught', () {
      expect(
        oracle(
          (m, held) => AsyncConeEvaluator(
            m,
            heldBits: held,
            combinationalCells: const <String>{},
          ),
        ),
        isNotEmpty,
      );
    });
  });
}
