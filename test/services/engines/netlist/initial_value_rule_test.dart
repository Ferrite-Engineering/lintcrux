// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:path/path.dart' as p;

// `netlist/initial-value` over netlists real Yosys wrote
// (test/fixtures/systemverilog/netlist_initial_value/, recorded by
// tool/capture_netlist_fixtures.py). The expected findings are the ones
// lintcrux#71 lists for its `plant` module and what nested.sv's RTL says
// (see the fixture's PROVENANCE.md), never what this code printed.

const _fixture = 'test/fixtures/systemverilog/netlist_initial_value';

InitialValueScan _scan(String name, {String? top}) => const InitialValueReader()
    .readFile(File(p.join(_fixture, name)), topModule: top);

void main() {
  group('plant (lintcrux#71)', () {
    late List<InitialValueFinding> findings;
    setUp(() => findings = InitialValueRule.findings(_scan('plant.proc.json')));

    test('exactly three findings: q, cnt and flag', () {
      expect(
        findings.map((f) => f.signal).toList()..sort(),
        <String>['cnt', 'flag', 'q'],
      );
    });

    test('q is the output port on line 2', () {
      final q = findings.singleWhere((f) => f.signal == 'q');
      expect(q.portDirection, 'output');
      expect(q.span?.file, 'plant.sv');
      expect(q.span?.line, 2);
      expect(q.init, "1'b0");
      expect(q.module, 'plant');
    });

    test('cnt is declared on line 3 with an initializer', () {
      final cnt = findings.singleWhere((f) => f.signal == 'cnt');
      expect(cnt.portDirection, isNull);
      expect(cnt.span?.line, 3);
      expect(cnt.init, "4'b0000");
    });

    test('flag is reported at its declaration, line 4, for the value its '
        'initial block sets', () {
      final flag = findings.singleWhere((f) => f.signal == 'flag');
      expect(flag.span?.line, 4);
      expect(flag.init, "1'b1");
    });

    test('the ROMs, the net assignment and the automatic locals are not '
        'findings', () {
      final names = findings.map((f) => f.signal).toSet();
      for (final fine in <String>['rom', 'rom2', 'w', 't', 'u', 'ok', 'd']) {
        expect(names, isNot(contains(fine)), reason: fine);
      }
    });

    test('the two ROMs are memories in the netlist, never scanned wires', () {
      // The recording has both ROMs as memories filled by `$meminit` cells
      // (the issue's `$readmemh` and array initializer), and the reader
      // keeps no wire of either name.
      final doc =
          jsonDecode(
                File(p.join(_fixture, 'plant.proc.json')).readAsStringSync(),
              )
              as Map<String, dynamic>;
      final plant =
          (doc['modules'] as Map<String, dynamic>)['plant']
              as Map<String, dynamic>;
      expect(
        (plant['memories'] as Map<String, dynamic>).keys.toSet(),
        <String>{'rom', 'rom2'},
      );
      final scanned = _scan('plant.proc.json').wires.map((w) => w.name);
      expect(scanned, isNot(contains('rom')));
      expect(scanned, isNot(contains('rom2')));
    });

    test('each finding carries the key Verilator PROCASSINIT gives', () {
      expect(
        {for (final f in findings) f.signal: f.mergeKey},
        <String, String>{
          'q': 'init/signal:plant.q',
          'cnt': 'init/signal:plant.cnt',
          'flag': 'init/signal:plant.flag',
        },
      );
    });
  });

  group('nested (yosys-slang flattens while it reads)', () {
    test('one finding per instance wire, keyed by its instance path', () {
      final findings = InitialValueRule.findings(_scan('nested.proc.json'));
      expect(
        {for (final f in findings) f.signal: f.mergeKey},
        <String, String>{
          'u_a.acc': 'init/signal:top.u_a.acc',
          'u_b.acc': 'init/signal:top.u_b.acc',
          'u_c.acc': 'init/signal:top.u_c.acc',
          'u_once.s': 'init/signal:top.u_once.s',
        },
      );
      final acc = findings.where((f) => f.signal.endsWith('.acc'));
      expect(acc.map((f) => f.span?.line).toSet(), <int>{2});
      expect(
        findings.singleWhere((f) => f.signal == 'u_c.acc').init,
        "8'b00000000",
      );
    });
  });

  group('instance paths in a netlist that keeps the hierarchy', () {
    // Hand-written in the shape `read_verilog` leaves a design after `proc`
    // (no flatten): `leaf` instantiated twice, `once` once, `deep` once under
    // `leaf`. Only a module with exactly one path from the top has a key.
    String doc() => jsonEncode(<String, Object?>{
      'creator': 'hand-written',
      'modules': <String, Object?>{
        'top': <String, Object?>{
          'attributes': <String, Object?>{
            'top': '00000000000000000000000000000001',
          },
          'ports': <String, Object?>{},
          'cells': <String, Object?>{
            'u_a': <String, Object?>{'type': 'leaf', 'connections': {}},
            'u_b': <String, Object?>{'type': 'leaf', 'connections': {}},
            'u_once': <String, Object?>{'type': 'once', 'connections': {}},
            r'$add$top.v:3$1': <String, Object?>{
              'type': r'$add',
              'connections': {},
            },
          },
          'netnames': <String, Object?>{
            'r': _net(init: '0', src: 'top.v:2.9-2.10'),
          },
        },
        'leaf': <String, Object?>{
          'attributes': <String, Object?>{},
          'ports': <String, Object?>{},
          'cells': <String, Object?>{
            'u_deep': <String, Object?>{'type': 'deep', 'connections': {}},
          },
          'netnames': <String, Object?>{
            'acc': _net(init: '0000', src: 'leaf.v:2.15-2.18'),
          },
        },
        'deep': <String, Object?>{
          'attributes': <String, Object?>{},
          'ports': <String, Object?>{},
          'cells': <String, Object?>{},
          'netnames': <String, Object?>{'d': _net(init: '1')},
        },
        'once': <String, Object?>{
          'attributes': <String, Object?>{},
          'ports': <String, Object?>{
            's': <String, Object?>{
              'direction': 'output',
              'bits': <int>[2],
            },
          },
          'cells': <String, Object?>{},
          'netnames': <String, Object?>{'s': _net(init: '1')},
        },
      },
    });

    test('a module on one path is keyed by it; a shared one and everything '
        'below it are not', () {
      final scan = const InitialValueReader().readString(doc());
      expect(scan.instancePaths, <String, String>{
        'top': 'top',
        'once': 'top.u_once',
      });
      final keys = {
        for (final f in InitialValueRule.findings(scan))
          '${f.module}.${f.signal}': f.mergeKey,
      };
      expect(keys, <String, String?>{
        'top.r': 'init/signal:top.r',
        'leaf.acc': null,
        'deep.d': null,
        'once.s': 'init/signal:top.u_once.s',
      });
    });

    test('the port direction comes from the module that declares it', () {
      final scan = const InitialValueReader().readString(doc());
      final s = InitialValueRule.findings(
        scan,
      ).singleWhere((f) => f.signal == 's');
      expect(s.portDirection, 'output');
    });
  });

  group('the init value', () {
    InitialValueScan one(Object init) => const InitialValueReader().readString(
      jsonEncode(<String, Object?>{
        'modules': <String, Object?>{
          'm': <String, Object?>{
            'attributes': <String, Object?>{'top': 1},
            'netnames': <String, Object?>{
              'v': <String, Object?>{
                'hide_name': 0,
                'bits': <int>[2, 3, 4, 5],
                'attributes': <String, Object?>{'init': init},
              },
            },
          },
        },
      }),
    );

    test('with an x bit beside defined ones is still a start value', () {
      expect(InitialValueRule.findings(one('1x0x')).single.init, "4'b1x0x");
    });

    test('all x is no start value', () {
      expect(InitialValueRule.findings(one('xxxx')), isEmpty);
    });

    test('written as a number (write_json -compat-int) is read', () {
      expect(InitialValueRule.findings(one(5)).single.init, "3'b101");
    });
  });

  test('a truncated document fails the read rather than reading as clean', () {
    expect(
      () => const InitialValueReader().readString('{"modules": {"m": {'),
      throwsFormatException,
    );
  });
}

Map<String, Object?> _net({required String init, String? src}) =>
    <String, Object?>{
      'hide_name': 0,
      'bits': <int>[2],
      'attributes': <String, Object?>{'init': init, 'src': ?src},
    };
