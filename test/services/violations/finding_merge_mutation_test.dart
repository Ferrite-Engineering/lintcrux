// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

// Mutation proof for the merge's two decisions (standing rule 8): which
// findings are the same finding (key equality) and which of them is kept
// (precedence).
//
// The oracle states, from `FindingMerge`'s documented rules alone, what the
// merge of a fixed set of findings must be: which engine and rule each
// surviving finding has and which engines it names. The real merge keeps the
// oracle. Each deliberately broken variant (keys compared without case, keys
// compared by leaf register only, keys compared without their topic, keys
// that never match, the precedence reversed, first-party engines given no
// precedence) is run through the same function, and the oracle must reject
// every one of them.

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/source_location.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';

Violation _v(String engine, String rule, int line, String? key) => Violation(
  engineId: engine,
  ruleId: '$engine/$rule',
  severity: Severity.warning,
  message: '$rule $line',
  location: SourceLocation(file: '/p/top.sv', line: line, column: 1),
  raw: <String, dynamic>{'merge_key': ?key},
);

/// The findings every variant is run on.
final List<Violation> _input = <Violation>[
  // One crossing, three engines: cdc kept, the others named.
  _v('verilator', 'X', 1, 'crossing/reg:top.q'),
  _v('checkrtl', 'cdc', 2, 'crossing/reg:top.q'),
  _v('cdc', 'CDC_UNSYNC', 3, 'crossing/reg:top.q'),
  // Same register, another topic: its own finding.
  _v('checkrtl', 'rstglitch', 4, 'reset/reg:top.q'),
  // Case differs: Verilog names are case sensitive, so these stay apart.
  _v('slang', 'init', 5, 'init/signal:top.Count'),
  _v('verible', 'init', 6, 'init/signal:top.count'),
  // External engines only: the first by id (slang) kept.
  _v('verilator', 'PROCASSINIT', 7, 'init/signal:top.r'),
  _v('slang', 'init', 8, 'init/signal:top.r'),
  // One engine, one key, twice: two findings, nobody named.
  _v('svlint', 'dup', 9, 'init/signal:top.d'),
  _v('svlint', 'dup', 10, 'init/signal:top.d'),
  // A register in another module with the same leaf name.
  _v('constraints', 'Y', 11, 'crossing/reg:sub.q'),
  // A first-party engine that sorts after an external one by id is still
  // kept.
  _v('checkrtl', 'init', 12, 'init/signal:top.z'),
  _v('constraints', 'INIT', 13, 'init/signal:top.z'),
];

/// What the merge of [_input] must be, derived by hand from the rules:
/// `(engine, rule, line, also_reported_by)` per surviving finding, in order.
const List<(String, String, int, List<String>)> _expected =
    <(String, String, int, List<String>)>[
      ('cdc', 'cdc/CDC_UNSYNC', 3, <String>['checkrtl', 'verilator']),
      ('checkrtl', 'checkrtl/rstglitch', 4, <String>[]),
      ('slang', 'slang/init', 5, <String>[]),
      ('verible', 'verible/init', 6, <String>[]),
      ('slang', 'slang/init', 8, <String>['verilator']),
      ('svlint', 'svlint/dup', 9, <String>[]),
      ('svlint', 'svlint/dup', 10, <String>[]),
      ('constraints', 'constraints/Y', 11, <String>[]),
      ('constraints', 'constraints/INIT', 13, <String>['checkrtl']),
    ];

/// Every way [out] differs from [_expected].
List<String> _oracle(List<Violation> out) {
  final problems = <String>[];
  if (out.length != _expected.length) {
    problems.add('${out.length} findings, not ${_expected.length}');
  }
  for (var i = 0; i < out.length && i < _expected.length; i++) {
    final (engine, rule, line, also) = _expected[i];
    final v = out[i];
    if (v.engineId != engine || v.ruleId != rule || v.location.line != line) {
      problems.add('#$i is ${v.ruleId}@${v.location.line}, not $rule@$line');
    }
    final named = alsoReportedBy(v);
    if (named.join(',') != also.join(',')) {
      problems.add('#$i names $named, not $also');
    }
  }
  return problems;
}

String? _key(Violation v) => MergeKey.of(v);

/// The mutants: a name, the key function and the precedence it runs with.
final Map<String, (String? Function(Violation), int Function(String, String))>
_mutants =
    <String, (String? Function(Violation), int Function(String, String))>{
      'keys compared without case': (
        (v) => _key(v)?.toLowerCase(),
        FindingMerge.compareEngines,
      ),
      'keys compared by leaf register only': (
        (v) => _key(v)?.replaceFirst(RegExp(r':[^.]+\.'), ':'),
        FindingMerge.compareEngines,
      ),
      'keys compared without the topic': (
        (v) => _key(v)?.replaceFirst(RegExp('^[^/]+/'), ''),
        FindingMerge.compareEngines,
      ),
      'precedence reversed': (
        _key,
        (a, b) => FindingMerge.compareEngines(b, a),
      ),
      'first-party engines given no precedence': (
        _key,
        (a, b) => a.compareTo(b),
      ),
      'a key read with its line, so nothing ever matches': (
        (v) => _key(v) == null ? null : '${_key(v)}@${v.location.line}',
        FindingMerge.compareEngines,
      ),
    };

void main() {
  test('the real merge keeps the oracle', () {
    expect(_oracle(FindingMerge.merge(_input)), isEmpty);
  });

  for (final MapEntry(key: name, value: (keyOf, compare)) in _mutants.entries) {
    test('the oracle rejects: $name', () {
      final out = FindingMerge.merge(_input, keyOf: keyOf, compare: compare);
      expect(_oracle(out), isNotEmpty, reason: name);
    });
  }
}
