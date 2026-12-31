// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/flat_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/netlist_engine.dart';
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

    test('sync_clear: init_q selects a multiplexer directly, and through a '
        "second one reaches mem's write enable", () {
      // By hand from sync_clear.flat.json: init_q (bit 33) is the S of
      // $procmux$1 (sync_clear.sv:28), whose Y (bit 26) is the S of $11,
      // whose Y (bits 27 to 30) is the EN of $memwr_v2 $12 (memory mem). Three
      // control inputs, none masked (no flop with a reset is on the way):
      // the first is named, the other two are counted.
      final f = UnresetControlRule.findings(
        recorded('sync_clear'),
      ).singleWhere((f) => f.register == 'init_q');
      expect(f.control.cell.type, r'$mux');
      expect(f.control.port, 'S');
      expect(f.control.path, isEmpty);
      expect(f.control.cell.src, startsWith('sync_clear.sv:28'));
      expect(f.otherControls, 2);
      expect(f.maskedControls, 0);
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

  // Which ports are control inputs, pinned one by one on a two-cell netlist
  // written by hand: an unreset `$dff` (register `u`) whose Q (bit 10) is
  // wired straight to one port of one cell. The expected answers are the
  // list lintcrux#58 gives (a flop's EN, SRST, ARST, SET or CLR, the select
  // of a $mux/$pmux/$bmux, a memory port's enable), with the port names of
  // the Yosys internal cell library; the data, address and clock ports are
  // not control inputs.
  group('control inputs, one hand-written netlist each', () {
    const muxes = <String>{r'$mux', r'$pmux', r'$bmux'};
    const flops = <String>{
      r'$dff',
      r'$dffe',
      r'$adff',
      r'$adffe',
      r'$sdff',
      r'$sdffe',
      r'$sdffce',
      r'$dffsr',
      r'$dffsre',
    };

    // The unreset flop `u` drives [port] of a cell of [type] (register `t`
    // for a flop, memory `mem` for a memory), and nothing else. The target's
    // own output (bit 11) is a module output, so a multiplexer is read.
    FlatNetlist oneHop(String type, String port) {
      final output = switch (type) {
        _ when muxes.contains(type) => 'Y',
        _ when flops.contains(type) => 'Q',
        r'$memrd' || r'$memrd_v2' => 'DATA',
        r'$mem' || r'$mem_v2' => 'RD_DATA',
        _ => null,
      };
      return FlatNetlist(
        module: 'h',
        ports: const <FlatPort>[
          FlatPort(name: 'clk', direction: 'input', bits: <int>[2]),
          FlatPort(name: 'd', direction: 'input', bits: <int>[3]),
          FlatPort(name: 'y', direction: 'output', bits: <int>[11]),
        ],
        cells: <FlatCell>[
          const FlatCell(
            name: r'$driver$u',
            type: r'$dff',
            parameters: <String, String>{'WIDTH': '1'},
            outputs: <String>{'Q'},
            connections: <String, List<int>>{
              'CLK': <int>[2],
              'D': <int>[3],
              'Q': <int>[10],
            },
            src: 'h.sv:5.3',
          ),
          FlatCell(
            name: r'$target',
            type: type,
            parameters: const <String, String>{'WIDTH': '1', 'MEMID': r'\mem'},
            outputs: <String>{?output},
            connections: <String, List<int>>{
              port: const <int>[10],
              ?output: const <int>[11],
            },
            src: 'h.sv:9.3',
          ),
        ],
        nets: const <FlatNet>[
          FlatNet(name: 'u', bits: <int>[10], src: 'h.sv:3.9'),
          FlatNet(name: 't', bits: <int>[11], src: 'h.sv:4.9'),
        ],
      );
    }

    for (final (type, port) in <(String, String)>[
      (r'$dffe', 'EN'),
      (r'$adffe', 'EN'),
      (r'$sdffe', 'EN'),
      (r'$sdffce', 'EN'),
      (r'$dffsre', 'EN'),
      (r'$sdff', 'SRST'),
      (r'$sdffe', 'SRST'),
      (r'$sdffce', 'SRST'),
      (r'$adff', 'ARST'),
      (r'$adffe', 'ARST'),
      (r'$dffsr', 'SET'),
      (r'$dffsr', 'CLR'),
      (r'$dffsre', 'SET'),
      (r'$dffsre', 'CLR'),
      (r'$mux', 'S'),
      (r'$pmux', 'S'),
      (r'$bmux', 'S'),
      (r'$memwr_v2', 'EN'),
      (r'$memwr', 'EN'),
      (r'$memrd_v2', 'EN'),
      (r'$memrd', 'EN'),
      (r'$mem_v2', 'WR_EN'),
      (r'$mem_v2', 'RD_EN'),
      (r'$mem', 'WR_EN'),
      (r'$mem', 'RD_EN'),
    ]) {
      test('$port of $type is a control input', () {
        final f = UnresetControlRule.findings(oneHop(type, port)).single;
        expect(f.register, 'u');
        expect(f.control.cell.type, type);
        expect(f.control.port, port);
        expect(f.control.index, 0);
        expect(f.control.path, isEmpty);
        expect(f.control.targetRegister, flops.contains(type) ? 't' : null);
        expect(f.otherControls, 0);
        expect(f.maskedControls, 0);
      });
    }

    for (final (type, port) in <(String, String)>[
      (r'$dffe', 'D'),
      (r'$dff', 'CLK'),
      (r'$memwr_v2', 'DATA'),
      (r'$memwr_v2', 'ADDR'),
      (r'$memrd_v2', 'ADDR'),
      (r'$mem_v2', 'WR_DATA'),
      (r'$mux', 'A'),
      (r'$mux', 'B'),
    ]) {
      test('$port of $type is not', () {
        expect(UnresetControlRule.findings(oneHop(type, port)), isEmpty);
      });
    }
  });

  group('describeControl names the control input', () {
    UnresetControlHit hit(
      String type,
      String port, {
      String? target,
      Map<String, String> params = const <String, String>{},
    }) => UnresetControlHit(
      cell: FlatCell(
        name: r'$c',
        type: type,
        parameters: params,
        outputs: const <String>{},
        connections: <String, List<int>>{
          port: const <int>[1],
        },
      ),
      port: port,
      index: 0,
      path: const <FlatCell>[],
      targetRegister: target,
    );

    for (final (h, expected) in <(UnresetControlHit, String)>[
      (hit(r'$dffe', 'EN', target: 'vld'), 'its own enable'),
      (hit(r'$dffe', 'EN', target: 'cnt'), 'the enable of `cnt`'),
      (
        hit(r'$sdff', 'SRST', target: 'cnt'),
        'the synchronous reset of `cnt`',
      ),
      (
        hit(r'$adff', 'ARST', target: 'cnt'),
        'the asynchronous reset of `cnt`',
      ),
      (hit(r'$dffsr', 'SET', target: 'cnt'), 'the asynchronous set of `cnt`'),
      (
        hit(r'$dffsr', 'CLR', target: 'cnt'),
        'the asynchronous clear of `cnt`',
      ),
      (hit(r'$pmux', 'S'), r'the select of a multiplexer (`$pmux`)'),
      (
        hit(r'$memwr_v2', 'EN', params: const {'MEMID': r'\mem'}),
        'the write enable of memory `mem`',
      ),
      (
        hit(r'$memrd_v2', 'EN', params: const {'MEMID': r'\mem'}),
        'the read enable of memory `mem`',
      ),
      (
        hit(r'$mem_v2', 'WR_EN', params: const {'MEMID': r'\regs'}),
        'the write enable of memory `regs`',
      ),
      (
        hit(r'$mem_v2', 'RD_EN', params: const {'MEMID': r'\regs'}),
        'the read enable of memory `regs`',
      ),
      (hit(r'$memwr', 'EN'), 'a memory write enable'),
    ]) {
      test(expected, () {
        expect(NetlistEngine.describeControl(h, 'vld'), expected);
      });
    }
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
