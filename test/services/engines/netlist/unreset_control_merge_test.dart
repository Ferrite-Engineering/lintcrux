// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/hdl_language.dart';
import 'package:lintcrux/domain/interfaces/lint_engine.dart';
import 'package:lintcrux/domain/models/engine_config.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/engines/checkrtl/checkrtl_report.dart';
import 'package:lintcrux/services/engines/netlist/flat_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
import 'package:lintcrux/services/engines/netlist/unreset_control_rule.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:path/path.dart' as p;

import 'unreset_control_expected.dart';

// netlist/unreset-control and checkrtl's opt-in `xctrl` report the same
// register with the same key (`unreset/reg:<module>.<register>`), so a run
// with both shows it once. checkrtl's findings here are written by hand in
// the report's shape, with the register checkrtl names (lintcrux#58: checkrtl
// reports `data` of the issue's module `t` as `unreset_self`).

const _fallback = SourceLocation(file: 'x.sv', line: 1, column: 1);

final _paths = YosysSpanPathResolver(
  const LintRunRequest(
    sourceFiles: <String>[],
    binary: EngineBinaryConfig.system(),
    language: HdlLanguage.systemVerilog,
    projectRoot: '/project',
  ),
);

List<Violation> _netlist(String design) => <Violation>[
  for (final f in UnresetControlRule.findings(
    const FlatNetlistReader().readFile(
      File(p.join(unresetControlFixture, '$design.flat.json')),
    ),
  ))
    NetlistEngine().unresetControlViolation(f, _paths, _fallback),
];

Violation _xctrl(String module, String wire, String kind) =>
    CheckrtlFindingMapper.toViolation(
      CheckrtlFinding(
        rule: 'xctrl',
        kind: kind,
        severity: 'warning',
        text: 'register has no reset and no power-up value',
        module: module,
        wire: wire,
        src: '$module.sv:4.15',
        registerSrc: '$module.sv:11.3',
      ),
      paths: _paths,
      fallback: _fallback,
    );

void main() {
  test('t without ~vld: data from both engines is one finding, kept from '
      'netlist and naming checkrtl', () {
    final merged = FindingMerge.merge(<Violation>[
      ..._netlist('t_unmasked'),
      _xctrl('t', 'data', 'unreset_self'),
    ]);
    final v = merged.single;
    expect(v.engineId, 'netlist');
    expect(v.ruleId, 'netlist/unreset-control');
    expect(alsoReportedBy(v), <String>['checkrtl']);
  });

  test("the issue's t: checkrtl still reports data, which the netlist rule "
      'masks, so it shows once, from checkrtl', () {
    final merged = FindingMerge.merge(<Violation>[
      ..._netlist('t'),
      _xctrl('t', 'data', 'unreset_self'),
    ]);
    expect(merged.single.engineId, 'checkrtl');
  });

  test('stall: unreset_control on another register does not merge into '
      'vld', () {
    final merged = FindingMerge.merge(<Violation>[
      ..._netlist('stall'),
      _xctrl('stall', 'other', 'unreset_control'),
    ]);
    expect(merged, hasLength(2));
  });
}
