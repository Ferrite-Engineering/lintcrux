// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Mutation proof for object matching (standing rule 8): which SDC and XDC
// queries match an object of the design, and so which are reported as
// matching nothing.
//
// The oracle states, from the documented matching rules alone (a glob's `*`
// and `?` stop at `/` unless the query is -hierarchical, where a name found
// at any level counts; brackets are literal; a backslash escapes; -nocase
// ignores case; -regexp reads a regular expression), which findings the
// checks must make over a fixed design and a fixed SDC file. The real
// matcher keeps the oracle. Each deliberately broken matcher is run through
// the same checks, and the oracle must reject every one of them.

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/constraint_format.dart';
import 'package:lintcrux/services/engines/constraints/constraint_checks.dart';
import 'package:lintcrux/services/engines/constraints/constraint_design.dart';
import 'package:lintcrux/services/engines/constraints/constraint_parsers.dart';
import 'package:lintcrux/services/engines/yosys/yosys_elaboration.dart';

const _ports = <ElaboratedPort>[
  ElaboratedPort(name: 'clk', direction: 'input', width: 1),
  ElaboratedPort(name: 'rx', direction: 'input', width: 1),
  ElaboratedPort(name: 'led', direction: 'output', width: 2),
];

final _design = ConstraintDesign(
  ports: _ports,
  cells: const {'u_uart', 'u_uart/sync_reg[0]', 'u_uart/sync_reg[1]'},
  nets: const {'rx_q', 'u_uart/state', 'u_uart/Busy'},
  pins: const {'u_uart/sync_reg[0]/D', 'u_uart/sync_reg[1]/D'},
);

/// Each line is one query; the comment says what the rules make of it.
const _sdc = r'''
create_clock -period 10 [get_ports clk]
set_input_delay -clock clk 1 [get_ports rx]
set_output_delay -clock clk 1 [get_ports led*]
set_false_path -to [get_cells -hierarchical sync_reg*]
set_false_path -to [get_cells sync_reg*]
set_false_path -to [get_cells u_uart/sync_reg?0?]
set_false_path -to [get_nets -nocase u_uart/busy]
set_false_path -to [get_nets u_uart/busy]
set_false_path -to [get_nets -regexp {u_uart/st.*}]
set_false_path -to [get_nets {u_uart/sta\*}]
set_false_path -to [get_pins -hier */D]
set_false_path -to [get_nets rx]
set_false_path -to [get_pins u_uart/*]
set_false_path -to [get_ports {led[1]}]
set_false_path -to [get_ports led?1?]
''';

// Line 4: found at a lower level (-hierarchical).
// Line 5: not found: sync_reg* at the top, and * does not cross `/`.
// Line 6: found: ? matches a literal bracket character.
// Line 7: found: -nocase.
// Line 8: not found: Busy is not busy.
// Line 9: found by the regular expression.
// Line 10: not found: \* is a literal star.
// Line 11: found (-hier, */D at any level).
// Line 12: not found: rx is a port, not a net (rx_q is a different net).
// Line 13: not found: u_uart/* names u_uart's pins, and u_uart has none of
//          its own (the D pins belong to the register cells one level down).
// Line 14: a literal port bit that is there.
// Line 15: found: ? matches each bracket of led[1].
const List<String> _expected = <String>[
  'object-not-found@5',
  'object-not-found@8',
  'object-not-found@10',
  'object-not-found@12',
  'object-not-found@13',
];

List<String> _run(NameMatcher matcher) => [
  for (final f in checkConstraints(
    ports: _ports,
    files: [
      ParsedConstraintFile(
        path: '/p/t.sdc',
        format: ConstraintFormat.sdc,
        result: parseConstraintText(ConstraintFormat.sdc, _sdc),
      ),
    ],
    topModule: 'top',
    design: _design,
    matcher: matcher,
  ))
    '${f.ruleId}@${f.line}',
];

/// Every way [got] differs from [_expected].
List<String> _oracle(List<String> got) => [
  for (final e in _expected)
    if (!got.contains(e)) 'missing $e',
  for (final g in got)
    if (!_expected.contains(g)) 'unexpected $g',
];

bool _real(
  String pattern,
  String name, {
  required bool hierarchical,
  required bool regexp,
  required bool nocase,
}) => matchObjectName(
  pattern,
  name,
  hierarchical: hierarchical,
  regexp: regexp,
  nocase: nocase,
);

final Map<String, NameMatcher> _mutants = <String, NameMatcher>{
  'case ignored always':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(p, n, hierarchical: hierarchical, regexp: regexp, nocase: true),
  '-nocase ignored':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(
            p,
            n,
            hierarchical: hierarchical,
            regexp: regexp,
            nocase: false,
          ),
  '-hierarchical ignored':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(p, n, hierarchical: false, regexp: regexp, nocase: nocase),
  'every query hierarchical':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(p, n, hierarchical: true, regexp: regexp, nocase: nocase),
  '-regexp read as a glob':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(
            p,
            n,
            hierarchical: hierarchical,
            regexp: false,
            nocase: nocase,
          ),
  'a prefix is enough':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(
            p,
            n,
            hierarchical: hierarchical,
            regexp: regexp,
            nocase: nocase,
          ) ||
          n.startsWith(p.replaceAll('*', '')),
  'the escape dropped':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          _real(
            p.replaceAll(r'\', ''),
            n,
            hierarchical: hierarchical,
            regexp: regexp,
            nocase: nocase,
          ),
  'everything matches':
      (p, n, {required hierarchical, required regexp, required nocase}) => true,
  'nothing matches':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          false,
  'only exact names':
      (p, n, {required hierarchical, required regexp, required nocase}) =>
          p == n,
};

void main() {
  test('the real matcher keeps the oracle', () {
    expect(_oracle(_run(_real)), isEmpty);
  });

  for (final MapEntry(key: name, value: matcher) in _mutants.entries) {
    test('the oracle rejects: $name', () {
      expect(_oracle(_run(matcher)), isNotEmpty, reason: name);
    });
  }
}
