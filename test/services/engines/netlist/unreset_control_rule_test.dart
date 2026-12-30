// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/flat_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/unreset_control_rule.dart';
import 'package:path/path.dart' as p;

import 'unreset_control_expected.dart';

// `netlist/unreset-control` over the netlists real Yosys wrote for the
// fixtures in test/fixtures/systemverilog/netlist_unreset_control/, against
// the registers lintcrux#58 and the RTL name (unreset_control_expected.dart),
// never this rule's output.

FlatNetlist recorded(String design) => const FlatNetlistReader().readFile(
  File(p.join(unresetControlFixture, '$design.flat.json')),
);

Set<String> reported(List<UnresetControlFinding> findings) => <String>{
  for (final f in findings) f.register,
};

void main() {
  group('the fixtures give exactly the registers the issue and the RTL '
      'name', () {
    for (final entry in expectedUnresetRegisters.entries) {
      test(entry.key, () {
        final findings = UnresetControlRule.findings(recorded(entry.key));
        expect(reported(findings), entry.value);
        expect(
          findings.map((f) => f.register).toSet().length,
          findings.length,
          reason: 'one finding per register',
        );
      });
    }
  });

  group('what a finding says', () {
    test('stall: vld reaches its own enable, through the stall logic', () {
      final f = UnresetControlRule.findings(recorded('stall')).single;
      expect(f.module, 'stall');
      expect(f.control.port, 'EN');
      expect(f.control.targetRegister, 'vld');
      expect(identical(f.control.cell, f.flop), isTrue);
      expect(f.control.path, isNotEmpty);
      expect(
        f.control.path.map((c) => c.type),
        everyElement(isIn(<String>[r'$and', r'$not', r'$or', r'$logic_not'])),
      );
      expect(f.flop.src, startsWith('stall.sv:5'));
      expect(f.registerSrc, startsWith('stall.sv:3'));
      expect(f.mergeKey, 'unreset/reg:stall.vld');
    });

    test('t_unmasked: data reaches its own enable and is named, not the '
        'output port that carries it', () {
      final f = UnresetControlRule.findings(recorded('t_unmasked')).single;
      expect(f.register, 'data');
      expect(f.flop.src, startsWith('t_unmasked.sv:11'));
      expect(f.mergeKey, 'unreset/reg:t.data');
      expect(
        <String>[f.control.port, ...f.control.path.map((c) => c.type)],
        contains('EN'),
      );
    });

    test("noreset_ctrl: c2 mode is the enable of cnt; c3 clr selects acc's "
        'clear, a multiplexer, because acc also has an asynchronous reset', () {
      final byName = {
        for (final f in UnresetControlRule.findings(recorded('noreset_ctrl')))
          f.register: f,
      };
      expect(byName['mode']!.control.targetRegister, 'cnt');
      expect(byName['mode']!.control.port, 'EN');
      expect(byName['clr']!.control.cell.type, r'$mux');
      expect(byName['clr']!.control.port, 'S');
      expect(byName['clr']!.control.cell.src, startsWith('noreset_ctrl.sv:33'));
      expect(byName['vld']!.control.targetRegister, 'vld');
    });

    test('sync_clear: init_q reaches a memory write enable', () {
      final f = UnresetControlRule.findings(
        recorded('sync_clear'),
      ).singleWhere((f) => f.register == 'init_q');
      final types = <String>[
        f.control.cell.type,
        ...f.control.path.map((c) => c.type),
      ];
      expect(types, anyOf(contains(r'$memwr_v2'), contains(r'$mux')));
    });

    test('t: data reaches controls, and every one is masked by vld', () {
      // The rule's own count of what it masked: data reaches vld's enable
      // and data's own enable through load.
      final unmaskedNone = UnresetControlRule.findings(recorded('t'));
      expect(unmaskedNone, isEmpty);
      final without = UnresetControlRule.findings(
        recorded('t'),
        useResetValues: false,
      );
      final f = without.single;
      expect(f.register, 'data');
      expect(f.maskedControls, 0);
      expect(f.otherControls, greaterThanOrEqualTo(1));
    });
  });

  group('reset names', () {
    for (final name in <String>[
      'rst',
      'rst_n',
      'rstn',
      'arst_n',
      'srst',
      'nreset',
      'reset',
      'resetn',
      'presetn',
      'rst_ni',
      'sys_rst',
      'sysrst',
      'por',
      'por_n',
      'u_core.rst_sync',
      'RST_N',
    ]) {
      test('$name is a reset', () {
        expect(UnresetControlRule.isResetName(name), isTrue);
      });
    }
    for (final name in <String>[
      'clr',
      'first',
      'burst',
      'restore',
      'rstate',
      'flush',
      'u_rst.clr',
      'vld',
    ]) {
      test('$name is not', () {
        expect(UnresetControlRule.isResetName(name), isFalse);
      });
    }
  });

  group('classify', () {
    FlatCell cell(String type, {Map<String, String> params = const {}}) =>
        FlatCell(
          name: 'f',
          type: type,
          parameters: <String, String>{'WIDTH': '10', ...params},
          outputs: const <String>{'Q'},
          connections: const <String, List<int>>{
            'SRST': <int>[7],
            'Q': <int>[8, 9],
          },
        );

    test('a flop with no reset pin has none', () {
      for (final type in <String>[r'$dff', r'$dffe', r'$aldff', r'$aldffe']) {
        expect(
          UnresetControlRule.classify(cell(type), (_) => true)!.hasReset,
          isFalse,
          reason: type,
        );
      }
    });

    test('an asynchronous reset is one, with its value', () {
      final c = UnresetControlRule.classify(
        cell(r'$adffe', params: const {'ARST_VALUE': '1x'}),
        (_) => false,
      )!;
      expect(c.hasReset, isTrue);
      expect(c.resetValue, <int>[FlatNetlist.bitX, FlatNetlist.bit1]);
    });

    test('a synchronous clear is a reset only when a reset-named net drives '
        'it', () {
      final sdff = cell(r'$sdffe', params: const {'SRST_VALUE': '00'});
      expect(
        UnresetControlRule.classify(sdff, (b) => b == 7)!.hasReset,
        isTrue,
      );
      expect(
        UnresetControlRule.classify(sdff, (_) => false)!.hasReset,
        isFalse,
      );
    });

    test('a combinational cell is not a flop', () {
      expect(UnresetControlRule.classify(cell(r'$and'), (_) => true), isNull);
    });
  });

  test('a register inside an instance gets no merge key', () {
    expect(UnresetControlRule.mergeKeyFor('top', 'u_rx.cnt'), isNull);
    expect(UnresetControlRule.mergeKeyFor('top', 'cnt'), 'unreset/reg:top.cnt');
  });

  test('a netlist with no top module is a FormatException, never clean', () {
    expect(
      () => const FlatNetlistReader().readString(
        '{"modules": {"a": {"attributes": {}}}}',
      ),
      throwsFormatException,
    );
  });
}
