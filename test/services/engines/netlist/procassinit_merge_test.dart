// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/verilator/verilator_merge_keys.dart';
import 'package:lintcrux/services/engines/verilator/verilator_parser.dart';
import 'package:lintcrux/services/engines/verilator/verilator_sarif_parser.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

// lintcrux#71: when Verilator's PROCASSINIT fires on the same signal as
// `netlist/initial-value`, a run with both engines shows one finding. The
// Verilator side is what Verilator 5.052 printed for the same designs
// (plant.verilator.txt / .sarif, recorded by
// tool/capture_netlist_fixtures.py); the netlist side is the recorded Yosys
// netlist. Which signals merge comes from the RTL: PROCASSINIT fires where a
// process assigns a variable declared with a value (q, cnt), and not for a
// value set in an `initial` block (flag), which the issue's table says it
// misses.

final String _fixture = p.absolute(
  'test/fixtures/systemverilog/netlist_initial_value',
);

List<Violation> _verilatorText(String design) => VerilatorParser(
  rootPath: _fixture,
).parse(File(p.join(_fixture, '$design.verilator.txt')).readAsLinesSync());

List<Violation> _verilatorSarif(String design) => VerilatorSarifParser(
  rootPath: _fixture,
).parse(File(p.join(_fixture, '$design.verilator.sarif')).readAsStringSync())!;

List<Violation> _netlist(String design) {
  final scan = const InitialValueReader().readFile(
    File(p.join(_fixture, '$design.proc.json')),
  );
  final source = p.join(_fixture, '$design.sv');
  final request = LintRunRequest(
    sourceFiles: <String>[source],
    binary: const EngineBinaryConfig.system(),
    language: HdlLanguage.systemVerilog,
    projectRoot: _fixture,
  );
  final engine = NetlistEngine();
  return <Violation>[
    for (final f in InitialValueRule.findings(scan))
      engine.initialValueViolation(
        f,
        YosysSpanPathResolver(request),
        SourceLocation(file: source, line: 1, column: 1),
      ),
  ];
}

void main() {
  group('Verilator PROCASSINIT carries the netlist key', () {
    for (final channel in <String, List<Violation> Function(String)>{
      'text': _verilatorText,
      'SARIF': _verilatorSarif,
    }.entries) {
      test('from its ${channel.key} output', () {
        final keys = <String>{
          for (final v in channel.value('plant'))
            if (v.ruleId == 'verilator/PROCASSINIT') ?MergeKey.of(v),
        };
        expect(keys, <String>{'init/signal:plant.q', 'init/signal:plant.cnt'});
      });
    }

    test('a nested instance is keyed by its instance path', () {
      final keys = <String>{
        for (final v in _verilatorText('nested'))
          if (v.ruleId == 'verilator/PROCASSINIT') ?MergeKey.of(v),
      };
      expect(keys, <String>{
        'init/signal:top.u_c.acc',
        'init/signal:top.u_once.s',
      });
    });

    test('other rules carry none', () {
      final others = _verilatorText(
        'nested',
      ).where((v) => v.ruleId != 'verilator/PROCASSINIT');
      expect(others, isNotEmpty);
      for (final v in others) {
        expect(MergeKey.of(v), isNull, reason: v.ruleId);
      }
    });

    test('older Verilator without quotes round the instance still keys', () {
      expect(
        verilatorMergeKey(
          rule: 'PROCASSINIT',
          text:
              "Procedural assignment to declaration with initial value: 'q'\n"
              ': ... In instance top',
        ),
        'init/signal:top.q',
      );
      expect(
        verilatorMergeKey(rule: 'PROCASSINIT', text: "initial value: 'q'"),
        isNull,
        reason: 'no instance, no key: shown unmerged, never merged wrongly',
      );
    });
  });

  group('one finding per signal across both engines', () {
    test('plant: three findings; q and cnt name Verilator too', () {
      final merged = FindingMerge.merge(<Violation>[
        ..._verilatorText('plant'),
        ..._netlist('plant'),
      ]);
      expect(merged, hasLength(3));
      final bySignal = {for (final v in merged) v.raw['signal']: v};
      expect(bySignal.keys.toSet(), <String>{'q', 'cnt', 'flag'});
      for (final v in merged) {
        expect(v.engineId, 'netlist', reason: 'first-party precedence');
        expect(v.ruleId, 'netlist/initial-value');
      }
      expect(alsoReportedBy(bySignal['q']!), <String>['verilator']);
      expect(alsoReportedBy(bySignal['cnt']!), <String>['verilator']);
      expect(alsoReportedBy(bySignal['flag']!), isEmpty);
      // Verilator's location joins the kept finding's related locations.
      expect(
        bySignal['q']!.relatedLocations.map((l) => (l.line, l.column)),
        contains((2, 32)),
      );
    });

    test('nested: Verilator merges into the instance it names and no '
        'finding is lost', () {
      final merged = FindingMerge.merge(<Violation>[
        ..._verilatorText('nested'),
        ..._netlist('nested'),
      ]);
      final initial = merged.where((v) => v.ruleId == 'netlist/initial-value');
      expect(
        {for (final v in initial) v.raw['signal']: alsoReportedBy(v)},
        <String, List<String>>{
          'u_a.acc': <String>[],
          'u_b.acc': <String>[],
          'u_c.acc': <String>['verilator'],
          'u_once.s': <String>['verilator'],
        },
      );
      expect(
        merged.where((v) => v.ruleId == 'verilator/PROCASSINIT'),
        isEmpty,
      );
    });
  });
}
