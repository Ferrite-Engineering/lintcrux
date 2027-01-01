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

    test('tick_bad is a counter tick, but one register is below the two a '
        'counter tick needs: silent at every threshold down to 2', () {
      for (var n = 2; n <= 8; n++) {
        expect(
          EnableFromLogicRule.findings(scan, n),
          isEmpty,
          reason: 'threshold $n',
        );
      }
    });
  });

  group('structural mode (fanout.sv)', () {
    final scan = _scan('fanout');

    test('an unnamed compare of the counter that is the enable of four '
        'registers is reported at a threshold of four, as a counter tick', () {
      final findings = EnableFromLogicRule.findings(scan, 4);
      final f = findings.firstWhere((f) => f.span?.line == 34);
      expect(f.rule, NetlistRules.enableFromLogic);
      expect(f.signal, isNull, reason: 'the design never named it');
      expect(f.driverType, r'$eq');
      // `if (cnt == 4'd9)` on line 34, the enable of r0..r3; `cnt` steps
      // itself (line 30).
      expect(f.registers, 4);
      expect(f.flipFlops, 32);
      expect(f.fanOut, 4);
      expect(f.counterTick, isTrue);
    });

    test('the compare of the counter with three registers is a counter tick '
        'too: reported at four, and at every threshold up to eight', () {
      for (var n = 2; n <= 8; n++) {
        final findings = EnableFromLogicRule.findings(scan, n);
        expect(
          {for (final f in findings) f.span?.line: f.registers},
          <int, int>{34: 4, 41: 3},
          reason: 'threshold $n',
        );
        expect(findings.every((f) => f.counterTick), isTrue);
      }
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

    test('the default threshold is four, and a counter tick is reported '
        'from two registers', () {
      expect(EnableFromLogicRule.defaultThreshold, 4);
      expect(EnableFromLogicRule.counterTickThreshold, 2);
      expect(
        EnableFromLogicRule.findings(
          scan,
          EnableFromLogicRule.defaultThreshold,
        ).map((f) => f.span?.line),
        <int?>[34, 41],
      );
    });

    test('the counter test finds `cnt` and only `cnt`', () {
      final cnt = scan.nets.singleWhere((n) => n.name == 'cnt').bits.toSet();
      expect(EnableDrivers.counterBits(scan), cnt);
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
      expect(f.counterTick, isTrue, reason: '`cnt` steps itself (line 22)');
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

  group('counter ticks (tick.sv)', () {
    final scan = _scan('tick');

    test('at the default threshold exactly the three counter ticks are '
        'reported, each over two registers', () {
      final findings = EnableFromLogicRule.findings(
        scan,
        EnableFromLogicRule.defaultThreshold,
      );
      // Line 30 `cnt == 4'd4`, line 35 `run & (cnt == 4'd7)`, line 40
      // `down == 4'd0` (written by Yosys as `$logic_not`).
      expect(
        {for (final f in findings) f.span?.line: f.driverType},
        <int, String>{30: r'$eq', 35: r'$and', 40: r'$logic_not'},
      );
      expect(findings.every((f) => f.counterTick), isTrue);
      expect(findings.every((f) => f.registers == 2), isTrue);
    });

    test('at a threshold of two the other four enables are reported as '
        'plain logic, not as ticks', () {
      final findings = EnableFromLogicRule.findings(scan, 2);
      expect(
        {for (final f in findings) f.span?.line: f.counterTick},
        <int, bool>{
          30: true,
          35: true,
          40: true,
          45: false, // `cnt == limit`: an input, not a constant
          50: false, // `nxt == 4'd5`: `nxt` is `held` plus one
          55: false, // `(cnt == 4'd2) | run`: an OR, not an AND
          68: false, // `(mode == 2'd1) & (cnt == 4'd6)`: a state decode
        },
      );
    });

    test('the counter test finds `cnt` and `down`, not `held`, `nxt` or '
        '`mode`', () {
      Set<int> bits(String name) =>
          scan.nets.singleWhere((n) => n.name == name).bits.toSet();
      expect(EnableDrivers.counterBits(scan), <int>{
        ...bits('cnt'),
        ...bits('down'),
      });
    });

    test('with no counter tick the rule is as before: nothing at three', () {
      expect(
        EnableFromLogicRule.findings(
          scan,
          3,
          counterTick: (_, _, _) => false,
        ),
        isEmpty,
      );
    });
  });

  group('a state decode (decode.sv)', () {
    final scan = _scan('decode');

    test('is the enable of five registers: reported at four and at five, '
        'silent at six, and never a counter tick', () {
      for (final n in <int>[4, 5]) {
        final findings = EnableFromLogicRule.findings(scan, n);
        expect(findings, hasLength(1), reason: 'threshold $n');
        final f = findings.single;
        // `if (state == S_LOAD)` on line 20, the enable of r0..r4.
        expect(f.span?.line, 20);
        expect(f.driverType, r'$eq');
        expect(f.registers, 5);
        expect(f.counterTick, isFalse);
      }
      expect(EnableFromLogicRule.findings(scan, 6), isEmpty);
    });

    test('the state register is loaded with constants: no counter', () {
      expect(EnableDrivers.counterBits(scan), isEmpty);
    });
  });

  group('the counter test, on netlists written by hand', () {
    // Yosys JSON in the format write_json uses: `c` is a flip-flop whose Q
    // is bits 10 and 11 and whose D is bits 20 and 21; `a` and `b` are a
    // 2-bit and a 1-bit input (bits 3, 4 and 5). [cells] drive bits 20, 21.
    EnableNetlistScan scan(String cells, {String? flop}) =>
        const EnableNetlistReader().readString('''
{"modules": {"m": {
  "attributes": {"top": "1"},
  "ports": {"clk": {"direction": "input", "bits": [2]},
            "a": {"direction": "input", "bits": [3, 4]},
            "b": {"direction": "input", "bits": [5]}},
  "cells": {
    ${flop ?? r'''
    "c": {"type": "$dff",
          "port_directions": {"CLK": "input", "D": "input", "Q": "output"},
          "connections": {"CLK": [2], "D": [20, 21], "Q": [10, 11]}},'''}
    $cells
  },
  "netnames": {}
}}}''');
    String cell(
      String name,
      String type,
      Map<String, List<Object>> ins,
      List<int> y,
    ) {
      final dirs = [for (final k in ins.keys) '"$k": "input"', '"Y": "output"'];
      final pins = [
        for (final MapEntry(:key, :value) in ins.entries) '"$key": $value',
        '"Y": $y',
      ];
      return '"$name": {"type": "$type", '
          '"port_directions": {${dirs.join(', ')}}, '
          '"connections": {${pins.join(', ')}}}';
    }

    const one = <Object>['"1"', '"0"'];
    final cases = <String, (String, String?, bool)>{
      'its Q plus a constant': (
        cell(
          's',
          r'$add',
          {
            'A': [10, 11],
            'B': one,
          },
          [20, 21],
        ),
        null,
        true,
      ),
      'a constant plus its Q': (
        cell(
          's',
          r'$add',
          {
            'A': one,
            'B': [10, 11],
          },
          [20, 21],
        ),
        null,
        true,
      ),
      'its Q minus a constant': (
        cell(
          's',
          r'$sub',
          {
            'A': [10, 11],
            'B': one,
          },
          [20, 21],
        ),
        null,
        true,
      ),
      'a constant minus its Q': (
        cell(
          's',
          r'$sub',
          {
            'A': one,
            'B': [10, 11],
          },
          [20, 21],
        ),
        null,
        false,
      ),
      'its Q plus an input': (
        cell(
          's',
          r'$add',
          {
            'A': [10, 11],
            'B': [3, 4],
          },
          [20, 21],
        ),
        null,
        false,
      ),
      'an input plus a constant': (
        cell(
          's',
          r'$add',
          {
            'A': [3, 4],
            'B': one,
          },
          [20, 21],
        ),
        null,
        false,
      ),
      r'its Q plus a constant, through a $pmux and a $mux': (
        '${cell('s', r'$add', {
              'A': [10, 11],
              'B': one,
            }, [30, 31])}, '
            '${cell('m', r'$mux', {
              'A': [30, 31],
              'B': <Object>['"0"', '"0"'],
              'S': [5],
            }, [32, 33])}, '
            '${cell('p', r'$pmux', {
              'A': [3, 4],
              'B': [32, 33],
              'S': [5],
            }, [20, 21])}',
        null,
        true,
      ),
      r'its Q, through a $pos, plus a constant': (
        '${cell('w', r'$pos', {
              'A': [10, 11],
            }, [30, 31])}, '
            '${cell('s', r'$add', {
              'A': [30, 31],
              'B': one,
            }, [20, 21])}',
        null,
        true,
      ),
      'a register split in two, each half its bits of one adder': (
        cell(
          's',
          r'$add',
          {
            'A': [10, 11],
            'B': one,
          },
          [20, 21],
        ),
        r'''
    "c0": {"type": "$dff",
           "port_directions": {"CLK": "input", "D": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [20], "Q": [10]}},
    "c1": {"type": "$dff",
           "port_directions": {"CLK": "input", "D": "input", "Q": "output"},
           "connections": {"CLK": [2], "D": [21], "Q": [11]}},''',
        true,
      ),
    };
    for (final MapEntry(key: what, value: (cells, flop, counts))
        in cases.entries) {
      test('a register loaded with $what ${counts ? 'is' : 'is not'} a '
          'counter', () {
        expect(
          EnableDrivers.counterBits(scan(cells, flop: flop)),
          counts ? <int>{10, 11} : isEmpty,
        );
      });
    }

    test('a counter compared through a wire with a constant, on either side, '
        'is a counter compare; compared with an input, or only partly a '
        'counter, it is not', () {
      final s = scan(
        '${cell('s', r'$add', {
          'A': [10, 11],
          'B': one,
        }, [20, 21])}, '
        '${cell('w', r'$pos', {
          'A': [10],
        }, [40])}, '
        '${cell('k', r'$eq', {
          'A': [40, 11],
          'B': one,
        }, [41])}, '
        '${cell('i', r'$eq', {
          'A': [10, 11],
          'B': [3, 4],
        }, [42])}, '
        '${cell('h', r'$eq', {
          'A': [10, 5],
          'B': one,
        }, [43])}, '
        '${cell('z', r'$reduce_or', {
          'A': [10, 11],
        }, [44])}, '
        '${cell('r', r'$eq', {
          'A': one,
          'B': [10, 11],
        }, [45])}, '
        '${cell('j', r'$eq', {
          'A': one,
          'B': [3, 4],
        }, [46])}',
      );
      final counters = EnableDrivers.counterBits(s);
      bool compares(int bit) =>
          EnableDrivers.isCounterCompare(s, s.driverOf[bit]!, counters);
      expect(compares(41), isTrue);
      expect(compares(42), isFalse);
      expect(compares(43), isFalse);
      expect(compares(44), isTrue);
      // The constant on the A side, as `4'd1 == cnt` reads: the same compare.
      expect(compares(45), isTrue);
      expect(compares(46), isFalse);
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
      expect(findings.single.counterTick, isTrue);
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
