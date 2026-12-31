// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/enable_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/enable_rules.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:path/path.dart' as p;

// `netlist/strobe-from-logic` and `netlist/enable-from-logic` (lintcrux#72)
// over netlists real Yosys wrote (test/fixtures/systemverilog/netlist_strobe/,
// recorded by tool/capture_netlist_fixtures.py). The expected findings come
// from the issue and from reading the RTL (the fixture's PROVENANCE.md),
// never from the rules' output.

const _fixture = 'test/fixtures/systemverilog/netlist_strobe';

EnableNetlistScan _scan(String design) => const EnableNetlistReader().readFile(
  File(p.join(_fixture, '$design.flat.json')),
);

final StrobeNamePatterns _defaults = StrobeNamePatterns(
  StrobeNamePatterns.defaults,
);

void main() {
  group('the issue example (strobe.sv), name mode', () {
    final scan = _scan('strobe');

    test('exactly one finding, on tick_bad, at its compare', () {
      final findings = StrobeFromLogicRule.findings(scan, _defaults);
      expect(findings, hasLength(1));
      final f = findings.single;
      expect(f.rule, NetlistRules.strobeFromLogic);
      expect(f.signal, 'tick_bad');
      expect(f.net, 'tick_bad');
      expect(f.driverType, r'$eq');
      // `assign tick_bad = (cnt == 4'd9);` is line 13; declared on line 8.
      expect(f.span?.line, 13);
      expect(f.declaration?.line, 8);
      // It is the enable of `b` alone: one 8-bit register, one cell input.
      expect(f.registers, 1);
      expect(f.flipFlops, 8);
      expect(f.fanOut, 1);
      expect(f.instances, 1);
    });

    test('tick_ok, a flop, and the logic at its point of use pass', () {
      final findings = StrobeFromLogicRule.findings(scan, _defaults);
      expect(findings.map((f) => f.signal), isNot(contains('tick_ok')));
    });

    test('the structural rule at the default threshold is silent: tick_bad '
        'is the enable of one register', () {
      expect(
        EnableFromLogicRule.findings(
          scan,
          EnableFromLogicRule.defaultThreshold,
        ),
        isEmpty,
      );
    });
  });

  group('structural mode (fanout.sv)', () {
    final scan = _scan('fanout');

    test('an unnamed compare that is the enable of four registers is '
        'reported at a threshold of four', () {
      final findings = EnableFromLogicRule.findings(scan, 4);
      expect(findings, hasLength(1));
      final f = findings.single;
      expect(f.rule, NetlistRules.enableFromLogic);
      expect(f.signal, isNull, reason: 'the design never named it');
      expect(f.driverType, r'$eq');
      // `if (cnt == 4'd9)` on line 34, the enable of r0..r3.
      expect(f.span?.line, 34);
      expect(f.registers, 4);
      expect(f.flipFlops, 32);
      expect(f.fanOut, 4);
    });

    test('the same at five, one register short, is silent', () {
      expect(EnableFromLogicRule.findings(scan, 5), isEmpty);
    });

    test('at three the compare with three registers is reported too, and '
        'the flop and the input still are not', () {
      final findings = EnableFromLogicRule.findings(scan, 3);
      expect(
        {for (final f in findings) f.span?.line: f.registers},
        <int, int>{34: 4, 41: 3},
      );
    });

    test('a flop-driven enable of eight registers is silent at every '
        'threshold, and so is an input-driven one of six', () {
      for (var n = 1; n <= 8; n++) {
        final lines = EnableFromLogicRule.findings(
          scan,
          n,
        ).map((f) => f.span?.line);
        // Line 47 is `if (wrap_q)`, line 58 `if (go)`.
        expect(lines, isNot(contains(47)), reason: 'threshold $n');
        expect(lines, isNot(contains(58)), reason: 'threshold $n');
      }
    });

    test('the default threshold is four', () {
      expect(EnableFromLogicRule.defaultThreshold, 4);
      expect(
        EnableFromLogicRule.findings(
          scan,
          EnableFromLogicRule.defaultThreshold,
        ).map((f) => f.span?.line),
        <int?>[34],
      );
    });

    test(
      'the name rule finds nothing: no signal here is named as a strobe',
      () {
        expect(StrobeFromLogicRule.findings(scan, _defaults), isEmpty);
      },
    );
  });

  group('logic at the point of use (gate.sv)', () {
    final scan = _scan('gate');

    test('one always block updating four registers under `tick_ok & run`, '
        'or under `tick_ok && run && !stall`, is silent; a compare gated by '
        'an input is reported', () {
      final findings = EnableFromLogicRule.findings(
        scan,
        EnableFromLogicRule.defaultThreshold,
      );
      expect(findings, hasLength(1));
      final f = findings.single;
      // `if ((cnt == 4'd9) & run)` on line 40, the enable of m0..m3.
      expect(f.span?.line, 40);
      expect(f.driverType, r'$and');
      expect(f.registers, 4);
      expect(f.signal, isNull);
    });

    test('the point-of-use enables are silent at every threshold', () {
      for (var n = 1; n <= 8; n++) {
        final lines = EnableFromLogicRule.findings(
          scan,
          n,
        ).map((f) => f.span?.line);
        // Line 26 is `if (tick_ok & run)`, line 33 the three-term one.
        expect(lines, isNot(contains(26)), reason: 'threshold $n');
        expect(lines, isNot(contains(33)), reason: 'threshold $n');
      }
    });

    test('name mode passes tick_ok, a flop, and names nothing else', () {
      expect(StrobeFromLogicRule.findings(scan, _defaults), isEmpty);
    });
  });

  group('the point-of-use exemption, on netlists written by hand', () {
    // Yosys JSON in the format write_json uses: `q` is a flop, `run` and
    // `go` inputs, `w` a 2-bit input; `y` is the enable under test.
    EnableNetlistScan scan(String cells) =>
        const EnableNetlistReader().readString('''
{"modules": {"m": {
  "attributes": {"top": "1"},
  "ports": {"clk": {"direction": "input", "bits": [2]},
            "run": {"direction": "input", "bits": [3]},
            "go": {"direction": "input", "bits": [4]},
            "w": {"direction": "input", "bits": [5, 6]}},
  "cells": {
    "q": {"type": "\$dff",
          "port_directions": {"CLK": "input", "D": "input", "Q": "output"},
          "connections": {"CLK": [2], "D": [3], "Q": [7]}},
    $cells
  },
  "netnames": {}
}}}''');
    String gate(String name, String type, List<Object> a, [List<Object>? b]) {
      final pins = b == null ? '"A": $a' : '"A": $a, "B": $b';
      final dirs = b == null
          ? '"A": "input", "Y": "output"'
          : '"A": "input", "B": "input", "Y": "output"';
      return '"$name": {"type": "$type", '
          '"port_directions": {$dirs}, "connections": {$pins, "Y": [$name]}}';
    }

    final cases = <String, (String, bool)>{
      'an inverted flop': (gate('20', r'$not', [7]), true),
      'an inverted input': (gate('20', r'$logic_not', [3]), true),
      'an AND of a flop and a constant': (
        gate('20', r'$and', [7], ['"1"']),
        true,
      ),
      'an OR of a flop and an input': (gate('20', r'$or', [7], [3]), false),
      'an AND with a two-bit operand': (
        gate('20', r'$logic_and', [7], [5, 6]),
        false,
      ),
      'an AND of a flop and an inverted AND': (
        '${gate('18', r'$and', [3], [4])}, '
            '${gate('19', r'$not', [18])}, '
            '${gate('20', r'$and', [7], [19])}',
        false,
      ),
      'an AND of an AND of an inverted input': (
        '${gate('18', r'$logic_not', [4])}, '
            '${gate('19', r'$and', [3], [18])}, '
            '${gate('20', r'$logic_and', [7], [19])}',
        true,
      ),
    };
    for (final MapEntry(key: what, value: (cells, passes)) in cases.entries) {
      test('$what ${passes ? 'is' : 'is not'} logic at the point of use', () {
        expect(EnableDrivers.isGateAtUse(scan(cells), 20), passes);
      });
    }
  });

  group('after flattening (hier.sv)', () {
    final scan = _scan('hier');

    test('name mode matches the leaf name, and two instances of one line '
        'are one finding', () {
      final findings = StrobeFromLogicRule.findings(scan, _defaults);
      expect(findings, hasLength(1));
      final f = findings.single;
      // `assign tick = (cnt == 3'd7);` on line 12 of pacer, in u_a and u_b.
      // u_a's tick also reaches the parent's line_stb; the name shown is the
      // one in the driver's own module.
      expect(f.signal, 'tick');
      expect(f.span?.line, 12);
      expect(f.instances, 2);
      expect(f.registers, 4);
    });

    test('structural mode names the same net and counts the instances', () {
      final findings = EnableFromLogicRule.findings(scan, 4);
      expect(findings, hasLength(1));
      expect(findings.single.signal, 'tick');
      expect(findings.single.instances, 2);
      expect(findings.single.registers, 4);
    });

    test(
      'with only the parent name in the list, the finding is named by it',
      () {
        final findings = StrobeFromLogicRule.findings(
          scan,
          StrobeNamePatterns(const <String>['*_stb']),
        );
        expect(findings.map((f) => f.signal), <String?>['line_stb']);
      },
    );
  });

  group('signal-name patterns', () {
    test('the defaults match ticks, strobes and clock enables', () {
      for (final name in <String>[
        'tick',
        'tick_ok',
        'tick_bad',
        'tick_1us',
        'btn_tick',
        'TICK',
        'u_uart.tick',
        'gen[2].u_rx.tick',
        'strobe',
        'strobe_54',
        'strobes',
        'line_stb',
        'mul_ce',
        'clk_en',
        'core_clk_en',
      ]) {
        expect(_defaults.matches(name), isTrue, reason: name);
      }
    });

    test('counts and other words are not strobes', () {
      for (final name in <String>[
        'tick_cnt',
        'tick_count',
        'strobe_counter',
        'last_ticks',
        'ticker',
        'cnt',
        'stb_q_x',
        'clken',
        'u_tick.data',
        'dmem_strobe',
      ]) {
        expect(_defaults.matches(name), isFalse, reason: name);
      }
    });

    test('a word matches whole name parts, a glob the whole name', () {
      final words = StrobeNamePatterns(const <String>['pulse', 'clk_en']);
      expect(words.matches('clear_pulse'), isTrue);
      expect(words.matches('pulsed'), isFalse);
      expect(words.matches('a_clk_en_b'), isTrue);
      expect(words.matches('clk_x_en'), isFalse);
      final globs = StrobeNamePatterns(const <String>['p?lse', '*_go']);
      expect(globs.matches('pulse'), isTrue);
      expect(globs.matches('pulse_x'), isFalse);
      expect(globs.matches('dma_go'), isTrue);
    });

    test('the leaf drops the instance path and an array index', () {
      expect(StrobeNamePatterns.leafOf('u_a.u_b.tick'), 'tick');
      expect(StrobeNamePatterns.leafOf('lane.stb[3]'), 'stb');
      expect(StrobeNamePatterns.leafOf('tick'), 'tick');
    });
  });

  group('settings', () {
    test('absent settings are the defaults', () {
      final names = EnableRuleSettings.strobeNames(const <String, Object?>{});
      expect(names.problem, isNull);
      expect(names.patterns!.patterns, StrobeNamePatterns.defaults);
      final fanOut = EnableRuleSettings.enableFanOut(
        const <String, Object?>{},
      );
      expect(fanOut.problem, isNull);
      expect(fanOut.threshold, EnableFromLogicRule.defaultThreshold);
    });

    test('given settings are read', () {
      expect(
        EnableRuleSettings.strobeNames(const <String, Object?>{
          'strobeNames': <String>['pulse', ' *_go '],
        }).patterns!.patterns,
        <String>['pulse', '*_go'],
      );
      expect(
        EnableRuleSettings.enableFanOut(const <String, Object?>{
          'enableFanOut': 16,
        }).threshold,
        16,
      );
    });

    for (final bad in <String, Object>{
      'a string': 'tick',
      'a list with a number': const <Object>['tick', 3],
      'an empty list': const <String>[],
      'a list of blanks': const <String>[' '],
    }.entries) {
      test('names given as ${bad.key} is a problem, never "no names"', () {
        final r = EnableRuleSettings.strobeNames(<String, Object?>{
          'strobeNames': bad.value,
        });
        expect(r.patterns, isNull);
        expect(r.problem, contains('strobeNames'));
      });
    }

    for (final bad in <String, Object>{
      'zero': 0,
      'a negative number': -2,
      'a fraction': 2.5,
      'a string': '8',
    }.entries) {
      test('a threshold given as ${bad.key} is a problem', () {
        final r = EnableRuleSettings.enableFanOut(<String, Object?>{
          'enableFanOut': bad.value,
        });
        expect(r.threshold, isNull);
        expect(r.problem, contains('enableFanOut'));
        expect(r.problem, contains('whole number of 1 or more'));
      });
    }
  });

  group('the reader', () {
    test('reads drivers, enables, inputs and named signals of the top', () {
      final scan = _scan('strobe');
      expect(scan.module, 'strobe');
      expect(scan.nets.map((n) => n.name), containsAll(<String>['tick_bad']));
      expect(scan.nets.any((n) => n.name.startsWith(r'$')), isFalse);
      final flops = scan.cells.where((c) => c.isFlop).toList();
      expect(flops.where((c) => c.enable != null), hasLength(2));
    });

    test('a netlist with no top is malformed, never clean', () {
      expect(
        () => const EnableNetlistReader().readString(
          '{"modules": {"m": {"cells": {}, "netnames": {}}}}',
        ),
        throwsFormatException,
      );
    });

    test('a truncated netlist is malformed', () {
      expect(
        () => const EnableNetlistReader().readString('{"modules": {"m": {'),
        throwsFormatException,
      );
    });
  });
}
