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
import 'package:lintcrux/services/engines/cdc/cdc_engine.dart';
import 'package:path/path.dart' as p;

// What the CDC engine reports for a design's top-level inputs (#66), from
// Yosys's own netlists of test/fixtures/verilog/cdc/cdc_async_input.sv and
// cdc_sync_inputs.sv (PROVENANCE.md), so nothing here needs Yosys. The
// expected findings are the RTL's answers in PROVENANCE.md, written before
// the engine handled top-level inputs; a finding is keyed by the line of the
// `always_ff` that writes the flop it is reported at. Only option keys and
// strings are used, so this file also runs against an engine without input
// handling (where every expectation of an asynchronous input fails).

const _fixture = 'test/fixtures/verilog/cdc';

/// A Yosys stand-in that answers the version probe and writes a recorded
/// netlist where the script asks for one. No yosys-slang.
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

void main() {
  late Directory temp;

  setUp(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp = Directory.systemTemp.createTempSync('cdc-inputs-');
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  /// The engine's findings for [name] (top [top]) from the netlist the
  /// [frontend] recorded, with [options] and the constraint file [xdc] when
  /// given.
  Future<List<Violation>> run(
    String name,
    String top,
    String frontend, {
    Map<String, Object?> options = const <String, Object?>{},
    String? xdc,
  }) async {
    final source = File(
      p.join(_fixture, '$name.sv'),
    ).copySync(p.join(temp.path, '$name.sv')).path;
    final json = File(
      p.join(_fixture, '$name.$frontend.json'),
    ).readAsStringSync();
    final constraints = <String>[
      if (xdc != null)
        (File(p.join(temp.path, 'board.xdc'))..writeAsStringSync(xdc)).path,
    ];
    final violations =
        await CdcEngine(
              processRunner: _RecordedYosys(json),
              tempDirectory: temp,
            )
            .run(
              LintRunRequest(
                sourceFiles: <String>[source],
                binary: const EngineBinaryConfig.system(),
                language: HdlLanguage.verilog,
                topModule: top,
                projectRoot: temp.path,
                options: options,
                constraintFiles: constraints,
              ),
            )
            .toList();
    final failures = violations.where((v) => v.isAnalysisFailure).toList();
    expect(failures, isEmpty, reason: failures.map((v) => v.message).join());
    return violations;
  }

  /// The findings, as rule and line: every error and warning.
  Set<(String, int)> findings(List<Violation> violations) => <(String, int)>{
    for (final v in violations)
      if (v.severity == Severity.error || v.severity == Severity.warning)
        (v.ruleId, v.location.line),
  };

  Violation at(List<Violation> violations, String rule, int line) =>
      violations.singleWhere(
        (v) => v.ruleId == rule && v.location.line == line,
        orElse: () => fail('no $rule at line $line: ${findings(violations)}'),
      );

  Violation summaryOf(List<Violation> violations) =>
      violations.singleWhere((v) => v.ruleId == 'cdc/summary');

  List<String> notesOf(List<Violation> violations) => <String>[
    for (final v in violations)
      if (v.ruleId == 'cdc/analysis-note') v.message,
  ];

  const onlyOneDomain =
      'only 1 clock domain(s) found, so no crossings are possible';

  for (final frontend in <String>['yosys', 'slang']) {
    group('$frontend netlist: cdc_async_input.sv', () {
      Future<List<Violation>> uart({
        Map<String, Object?> options = const <String, Object?>{},
        String? xdc,
      }) => run(
        'cdc_async_input',
        'cdc_async_uart',
        frontend,
        options: options,
        xdc: xdc,
      );

      test('u1: the loopback multiplexer before the synchronizer of an '
          'inferred asynchronous rx mixes async:rx with clk', () async {
        final v = await uart();
        final mixed = at(v, 'cdc/mixed-domain-logic', 20);
        expect(mixed.severity, Severity.error);
        expect(mixed.raw['src_domain'], 'async:rx');
        expect(mixed.raw['mixed_domains'], <String>['async:rx', 'clk']);
        expect(mixed.message, contains('`rx`'));
      });

      test('u2: an inverter before the synchronizer of rx2 is '
          'logic-before-sync, a warning', () async {
        final v = await uart();
        final inverter = at(v, 'cdc/logic-before-sync', 24);
        expect(inverter.severity, Severity.warning);
        expect(inverter.raw['src_domain'], 'async:rx2');
        expect(inverter.raw['capture_logic'], 'inverter');
      });

      test('u3 and loopback: nothing else is reported', () async {
        final v = await uart();
        expect(findings(v), <(String, int)>{
          ('cdc/mixed-domain-logic', 20),
          ('cdc/logic-before-sync', 24),
        });
      });

      test('the summary counts the three crossings and says how each input '
          'was treated', () async {
        final v = await uart();
        final summary = summaryOf(v);
        expect(
          summary.message,
          startsWith(
            'CDC analyzed 1 clock domain(s) (clk) and found 3 crossing(s), '
            '2 unsafe.',
          ),
        );
        expect(
          summary.message,
          contains(
            'Top-level inputs: 3 asynchronous (`rx`, `rx2` and `rx3`, '
            'inferred from a synchronizer), 1 treated as synchronous to the '
            'flops that sample it. Declare an asynchronous input with the '
            'cdc asyncInputs option or --cdc-async-input.',
          ),
        );
        expect(summary.raw['inputs'], <String, String>{
          'loopback': 'assumed',
          'rx': 'inferred',
          'rx2': 'inferred',
          'rx3': 'inferred',
        });
        expect(notesOf(v), isNot(contains(onlyOneDomain)));
      });

      test(
        'strict: the inverter is an error and u3 has no ASYNC_REG',
        () async {
          final v = await uart(options: <String, Object?>{'strict': true});
          expect(at(v, 'cdc/logic-before-sync', 24).severity, Severity.error);
          final unmarked = at(v, 'cdc/missing-async-reg', 28);
          expect(unmarked.raw['src_domain'], 'async:rx3');
          expect(unmarked.raw['unmarked_stages'], <String>['u3a', 'u3b']);
        },
      );

      test('an XDC set_input_delay -clock makes rx3 synchronous: u3 is no '
          'crossing', () async {
        final v = await uart(
          xdc:
              'create_clock -period 10.000 -name clk [get_ports clk]\n'
              'set_input_delay -clock clk 1.000 [get_ports rx3]\n',
        );
        expect(findings(v), <(String, int)>{
          ('cdc/mixed-domain-logic', 20),
          ('cdc/logic-before-sync', 24),
        });
        final summary = summaryOf(v);
        expect(
          summary.message,
          startsWith(
            'CDC analyzed 1 clock domain(s) (clk) and found 2 crossing(s), '
            '2 unsafe.',
          ),
        );
        expect(
          summary.message,
          contains(
            'Top-level inputs: 2 asynchronous (`rx` and `rx2`, inferred from '
            'a synchronizer), 2 treated as synchronous to the flops that '
            'sample them (1 by set_input_delay).',
          ),
        );
        expect((summary.raw['inputs'] as Map)['rx3'], 'constraint');
      });

      test('a declaration beats a set_input_delay, with a note', () async {
        final v = await uart(
          options: <String, Object?>{
            'asyncInputs': <Object?>['rx3'],
          },
          xdc: 'set_input_delay -clock clk 1.000 [get_ports rx3]\n',
        );
        expect((summaryOf(v).raw['inputs'] as Map)['rx3'], 'declared');
        expect(
          notesOf(v),
          contains(
            '`rx3` is declared asynchronous and a constraint file gives it a '
            'set_input_delay; it is treated as asynchronous',
          ),
        );
      });
    });

    group('$frontend netlist: cdc_sync_inputs.sv', () {
      Future<List<Violation>> sync({
        Map<String, Object?> options = const <String, Object?>{},
        String? xdc,
      }) => run(
        'cdc_sync_inputs',
        'cdc_sync_inputs',
        frontend,
        options: options,
        xdc: xdc,
      );

      test('an XDC giving every input a set_input_delay keeps the 2.0 '
          'words', () async {
        final v = await sync(
          xdc:
              'create_clock -period 10.000 -name clk [get_ports clk]\n'
              'set_input_delay -clock clk 1.000 [all_inputs]\n',
        );
        expect(findings(v), isEmpty);
        expect(
          summaryOf(v).message,
          'CDC analyzed 1 clock domain(s) (clk) and found 0 crossing(s), '
          '0 unsafe.',
        );
        expect(notesOf(v), <String>[onlyOneDomain]);
        expect(summaryOf(v).raw['inputs'], <String, String>{
          'din': 'constraint',
          'en': 'constraint',
          'rst': 'constraint',
        });
      });

      test('an XDC delay on a port the design does not have keeps the 2.0 '
          'words', () async {
        final v = await sync(
          xdc: 'set_input_delay -clock clk 1.000 [get_ports other_rx]\n',
        );
        expect(
          summaryOf(v).message,
          'CDC analyzed 1 clock domain(s) (clk) and found 0 crossing(s), '
          '0 unsafe.',
        );
      });

      test('a design whose inputs are synchronous is clean, in its 2.0 '
          'words', () async {
        final v = await sync();
        expect(findings(v), isEmpty);
        expect(
          summaryOf(v).message,
          'CDC analyzed 1 clock domain(s) (clk) and found 0 crossing(s), '
          '0 unsafe.',
        );
        expect(notesOf(v), <String>[onlyOneDomain]);
        expect(summaryOf(v).raw['inputs'], <String, String>{
          'din': 'assumed',
          'en': 'assumed',
          'rst': 'assumed',
        });
      });

      test('a declared asynchronous input with no synchronizer is '
          'unsync-single-bit at each flop that samples it', () async {
        final v = await sync(
          options: <String, Object?>{
            'asyncInputs': <Object?>['en'],
          },
        );
        expect(findings(v), <(String, int)>{
          ('cdc/unsync-single-bit', 12),
          ('cdc/unsync-single-bit', 15),
        });
        final valid = at(v, 'cdc/unsync-single-bit', 15);
        expect(valid.raw['src_domain'], 'async:en');
        expect(valid.raw['path'], 'en');
        expect(
          summaryOf(v).message,
          contains(
            'Top-level inputs: 1 asynchronous (`en`, declared), 2 treated as '
            'synchronous to the flops that sample them.',
          ),
        );
        expect(notesOf(v), isNot(contains(onlyOneDomain)));
      });

      test('a declaration that names no input says so and declares '
          'nothing', () async {
        final v = await sync(
          options: <String, Object?>{
            'asyncInputs': <Object?>['nope'],
          },
        );
        expect(findings(v), isEmpty);
        expect(
          notesOf(v),
          contains(
            'asyncInputs: `nope` matches no top-level input of '
            'cdc_sync_inputs that is not a clock, so it declares nothing',
          ),
        );
      });

      test('a declaration that is not a list says so', () async {
        final v = await sync(
          options: <String, Object?>{'asyncInputs': 'en'},
        );
        expect(findings(v), isEmpty);
        expect(
          notesOf(v),
          contains(
            'asyncInputs must be a list of top-level input names; it was '
            'ignored',
          ),
        );
      });
    });
  }
}
