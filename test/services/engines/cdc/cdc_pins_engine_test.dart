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

// What the CDC engine reports for the per-pin, mixed-domain, logic before a
// synchronizer and reconvergence fixtures (test/fixtures/verilog/cdc/
// cdc_pins.sv and cdc_reconv_bus.sv), from Yosys's own netlists of them
// (PROVENANCE.md), so nothing here needs Yosys. The expected findings are the
// RTL's answers in PROVENANCE.md, written before the engine handled them; a
// finding is keyed by the line of the `always_ff` that writes the flop it is
// reported at.

const _fixture = 'test/fixtures/verilog/cdc';

/// A Yosys stand-in that answers the version probe and writes a recorded
/// netlist where the script asks for one. No yosys-slang: the built-in
/// reader is what the engine believes it ran, whichever netlist is handed
/// back, and the analysis reads both the same way.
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
      // The slang probe, and anything else that is not the elaboration.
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
    temp = Directory.systemTemp.createTempSync('cdc-pins-');
  });

  tearDown(() {
    YosysAvailabilityService.resetSlangProbeCacheForTesting();
    temp.deleteSync(recursive: true);
  });

  /// The engine's findings for [name] (top [top]) from the netlist the
  /// [frontend] recorded, in strict mode when [strict].
  Future<List<Violation>> run(
    String name,
    String top,
    String frontend, {
    bool strict = false,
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
                language: HdlLanguage.verilog,
                topModule: top,
                projectRoot: temp.path,
                options: <String, Object?>{if (strict) 'strict': true},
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

  // cdc_pins.sv. p1, p2, p3: a crossing into D, the enable and the
  // synchronous reset. p4: logic mixing clk_a and clk_c before a clk_b flop.
  // p5: logic mixing clk_a with the flop's own clk_b. p6: an inverter before
  // a two-flop chain. p7: a marked synchronizer. p8: an unmarked one, which
  // only strict mode asks about. p9: a marked single flop in use.
  const pinsDefault = <(String, int)>{
    ('cdc/unsync-single-bit', 23),
    ('cdc/unsync-single-bit', 27),
    ('cdc/unsync-single-bit', 32),
    ('cdc/mixed-domain-logic', 37),
    ('cdc/mixed-domain-logic', 41),
    ('cdc/logic-before-sync', 45),
    ('cdc/unsync-single-bit', 57),
  };

  for (final frontend in <String>['yosys', 'slang']) {
    group('$frontend netlist: cdc_pins.sv', () {
      test('each case is reported under its own rule', () async {
        final violations = await run('cdc_pins', 'cdc_pins', frontend);
        expect(findings(violations), pinsDefault);
      });

      test('mixed-domain logic is one finding per flop, naming every '
          'clock and source', () async {
        final violations = await run('cdc_pins', 'cdc_pins', frontend);
        final p4 = at(violations, 'cdc/mixed-domain-logic', 37);
        expect(p4.severity, Severity.error);
        expect(p4.message, contains('clk_a'));
        expect(p4.message, contains('clk_c'));
        expect(p4.message, contains('`a`'));
        expect(p4.message, contains('`cq`'));
        expect(p4.message, contains('`r4`'));
        expect(p4.raw['dst_register'], isNotNull);
        expect(p4.raw['mixed_domains'], <String>['clk_a', 'clk_c']);
        expect(p4.raw['merge_key'], 'crossing/reg:cdc_pins.r4');
        final p5 = at(violations, 'cdc/mixed-domain-logic', 41);
        expect(p5.raw['mixed_domains'], <String>['clk_a', 'clk_b']);
        // The single crossings of p4 are not also reported one by one.
        expect(
          violations.where((v) => v.location.line == 37),
          hasLength(1),
        );
      });

      test(
        'an inverter before a synchronizer is a warning by default',
        () async {
          final violations = await run('cdc_pins', 'cdc_pins', frontend);
          final p6 = at(violations, 'cdc/logic-before-sync', 45);
          expect(p6.severity, Severity.warning);
          expect(p6.raw['capture_logic'], 'inverter');
          expect(p6.message, contains('inverter'));
          expect(p6.raw['merge_key'], 'crossing/reg:cdc_pins.r6');
        },
      );

      test('strict mode asks for ASYNC_REG and makes the inverter an '
          'error', () async {
        final violations = await run(
          'cdc_pins',
          'cdc_pins',
          frontend,
          strict: true,
        );
        expect(findings(violations), <(String, int)>{
          ...pinsDefault,
          ('cdc/missing-async-reg', 53),
        });
        expect(
          at(violations, 'cdc/logic-before-sync', 45).severity,
          Severity.error,
        );
        final p8 = at(violations, 'cdc/missing-async-reg', 53);
        expect(p8.raw['unmarked_stages'], <String>['s8a', 's8b']);
        expect(p8.message, contains('`s8a`'));
        expect(p8.raw['merge_key'], 'async-reg/reg:cdc_pins.s8a');
        // The marked synchronizer stays silent in strict mode too.
        expect(violations.where((v) => v.location.line == 49), isEmpty);
      });

      test('the summary counts the findings by rule', () async {
        final violations = await run('cdc_pins', 'cdc_pins', frontend);
        final summary = violations.singleWhere(
          (v) => v.ruleId == 'cdc/summary',
        );
        expect(summary.raw['by_rule'], <String, int>{
          'cdc/unsync-single-bit': 4,
          'cdc/mixed-domain-logic': 2,
          'cdc/logic-before-sync': 1,
        });
        expect(summary.raw['strict'], isFalse);
        expect(summary.message, contains('2 cdc/mixed-domain-logic'));
        // p4 is two crossings and one finding.
        expect(summary.raw['unsafe'], 8);
      });

      test('every crossing finding carries its flop and a merge key', () async {
        final violations = await run('cdc_pins', 'cdc_pins', frontend);
        for (final v in violations) {
          if (v.ruleId == 'cdc/summary') continue;
          expect(v.raw['dst_register'], isA<String>(), reason: v.message);
          expect(
            v.raw['merge_key'],
            startsWith('crossing/reg:cdc_pins.'),
            reason: v.message,
          );
        }
        expect(
          at(violations, 'cdc/unsync-single-bit', 23).raw['merge_key'],
          'crossing/reg:cdc_pins.r1',
        );
      });
    });

    group('$frontend netlist: cdc_reconv_bus.sv', () {
      test('the bus synchronized bit by bit and the reconvergence are '
          'reported; the Gray bus and the second synchronizer are '
          'not', () async {
        final violations = await run(
          'cdc_reconv_bus',
          'cdc_reconv_bus',
          frontend,
        );
        expect(findings(violations), <(String, int)>{
          ('cdc/per-bit-sync-bus', 24),
          ('cdc/reconvergence', 35),
        });
        final r1 = at(violations, 'cdc/reconvergence', 35);
        expect(r1.severity, Severity.warning);
        expect(r1.message, contains('`x_a`'));
        expect(r1.message, contains('`y_a`'));
        expect(r1.message, contains('clk_a'));
        expect(r1.message, contains('clk_b'));
        expect(r1.raw['signals'], <String>['x_a', 'y_a']);
        expect(r1.raw['merge_key'], 'reconvergence/reg:cdc_reconv_bus.q[2]');
        expect(r1.raw['dst_register'], isA<String>());
        // Both synchronizers' first stages are related, on line 34.
        expect(
          r1.relatedLocations.map((l) => l.line).toSet(),
          <int>{34},
        );
        final summary = violations.singleWhere(
          (v) => v.ruleId == 'cdc/summary',
        );
        expect(summary.raw['reconvergences'], 1);
      });
    });
  }

  test('a run with only 2.0 findings keeps the 2.0 summary sentence', () async {
    // A baseline frozen before 2.1 holds the summary note in its words; a
    // design whose findings did not change must not report it as new.
    final violations = await run('cdc_holes', 'cdc_holes', 'yosys');
    final summary = violations.singleWhere((v) => v.ruleId == 'cdc/summary');
    expect(
      summary.message,
      'CDC analyzed 2 clock domain(s) (clk_a, clk_b) and found 6 '
      'crossing(s), 2 unsafe.',
    );
    expect(summary.raw['by_rule'], <String, int>{'cdc/unsync-single-bit': 2});
  });
}
