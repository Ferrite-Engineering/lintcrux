// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/iob_flop_rule.dart';
import 'package:path/path.dart' as p;

import 'iob_flop_rule_test.dart' as iob show fdPrimsOracle, iobSrlOracle;
import 'sync_in_srl_rule_test.dart'
    as srl
    show
        findingsFor,
        iobSrlOracle,
        srlMixedOracle,
        srlPortOracle,
        srlPortUntied,
        srlPortUntiedOracle;

// Mutation proof for `netlist/iob-flop` and `netlist/sync-in-srl` (standing
// rule 8): each decision is replaced by a deliberately broken variant
// through the rule's test parameters, and the oracles (lintcrux#63's table
// and a reading of the RTL, in the two rule tests) must reject it. The real
// rules pass the same oracles there.

const _fixture = 'test/fixtures/systemverilog/netlist_mapped';

Module _module(String file, String top) => const CdcNetlistReader(
  keepNetSource: true,
).readFile(File(p.join(_fixture, file)), topModule: top).modules[top]!;

/// Written by hand: an input that clocks a flop through an inverter
/// (`always @(negedge clk_in)` as the built-in reader can write it), and a
/// data input straight into that flop. Neither is a finding: `clk_in` is a
/// clock, `d` reaches its flop directly, `q` comes from a flop of its own.
Module _clockThroughLogic() {
  const b2 = NetBit(2);
  const b3 = NetBit(3);
  const b4 = NetBit(4);
  const b5 = NetBit(5);
  Port port(String name, PortDirection dir, NetBit bit) =>
      Port(name: name, direction: dir, bits: <BitRef>[bit]);
  Net net(String name, NetBit bit) => Net(
    name: name,
    bits: <BitRef>[bit],
    attributes: const <String, String>{},
  );
  Cell cell(String name, String type, Map<String, List<BitRef>> c) => Cell(
    name: name,
    type: type,
    parameters: const <String, String>{},
    attributes: const <String, String>{},
    portDirections: const <String, PortDirection>{},
    connections: c,
    hideName: true,
  );
  return Module(
    name: 'm',
    attributes: const <String, String>{},
    ports: <String, Port>{
      'clk_in': port('clk_in', PortDirection.input, b2),
      'd': port('d', PortDirection.input, b3),
      'q': port('q', PortDirection.output, b5),
    },
    cells: <String, Cell>{
      r'$not$1': cell(r'$not$1', r'$not', <String, List<BitRef>>{
        'A': <BitRef>[b2],
        'Y': <BitRef>[b4],
      }),
      r'$dff$2': cell(r'$dff$2', r'$dff', <String, List<BitRef>>{
        'CLK': <BitRef>[b4],
        'D': <BitRef>[b3],
        'Q': <BitRef>[b5],
      }),
    },
    nets: <String, Net>{
      'clk_in': net('clk_in', b2),
      'd': net('d', b3),
      'q': net('q', b5),
    },
  );
}

void main() {
  group('netlist/iob-flop', () {
    test('enable see-through: treating the enable mux as logic is caught', () {
      // The yosys-slang netlist keeps the enable as a `$mux` before a plain
      // flop: without seeing through it, `din` reads as logic and `en` as a
      // data input.
      final module = _module('iob_srl.slang.flat.json', 'iob_srl');
      expect(iob.iobSrlOracle(IobFlopRule.findings(module)), isTrue);
      expect(
        iob.iobSrlOracle(
          IobFlopRule.findings(module, seeThroughEnables: false),
        ),
        isFalse,
      );
    });

    test('shared flop: not asking what else the flop drives is caught', () {
      final module = _module('iob_srl.flat.json', 'iob_srl');
      expect(
        iob.iobSrlOracle(IobFlopRule.findings(module, checkSharedFlop: false)),
        isFalse,
      );
    });

    test('exemption table: an empty table is caught', () {
      final module = _module('io_prims.flat.json', 'io_prims');
      expect(IobFlopRule.findings(module), isEmpty);
      expect(
        IobFlopRule.findings(module, ioPrimitives: const <String>{}),
        isNotEmpty,
      );
    });

    test('flop table: an empty table, so FDRE and FDCE read as black-box '
        'logic, is caught', () {
      final module = _module('fd_prims.flat.json', 'fd_prims');
      expect(iob.fdPrimsOracle(IobFlopRule.findings(module)), isTrue);
      expect(
        iob.fdPrimsOracle(
          IobFlopRule.findings(
            module,
            flopPrimitives: const <String, FlopPrimitivePins>{},
          ),
        ),
        isFalse,
      );
    });

    test('clock exemption: a clock through logic taken for data is caught', () {
      final module = _clockThroughLogic();
      expect(IobFlopRule.findings(module), isEmpty);
      expect(
        IobFlopRule.findings(module, exemptClocks: false).map((f) => f.port),
        <String>['clk_in'],
      );
    });
  });

  group('netlist/sync-in-srl', () {
    test('the real rule passes every oracle', () {
      expect(srl.iobSrlOracle(srl.findingsFor('iob_srl')), isTrue);
      expect(srl.srlMixedOracle(srl.findingsFor('srl_mixed')), isTrue);
      expect(srl.srlPortOracle(srl.findingsFor('srl_port')), isTrue);
      expect(
        srl.srlPortUntiedOracle(
          srl.findingsFor('srl_port', stripped: srl.srlPortUntied),
        ),
        isTrue,
      );
    });

    test('output tie-back: not reading the name Yosys keeps on the SRL '
        'output is caught', () {
      expect(
        srl.iobSrlOracle(srl.findingsFor('iob_srl', matchByName: false)),
        isFalse,
      );
    });

    test('input tie-back: not following the data input back to a name is '
        'caught', () {
      expect(
        srl.srlPortOracle(srl.findingsFor('srl_port', matchByInput: false)),
        isFalse,
      );
    });

    test('untied report: dropping an SRL nothing ties back is caught (Yosys '
        '0.70 leaves no RTL span on the SRL)', () {
      expect(
        srl.srlPortUntiedOracle(
          srl.findingsFor(
            'srl_port',
            stripped: srl.srlPortUntied,
            reportUntied: false,
          ),
        ),
        isFalse,
      );
    });

    test('depth walk: naming only the flop the output net keeps is '
        'caught', () {
      expect(
        srl.iobSrlOracle(srl.findingsFor('iob_srl', walkToDepth: false)),
        isFalse,
      );
    });

    test('depth walk forward: naming only the flop the input reaches is '
        'caught', () {
      expect(
        srl.srlPortOracle(srl.findingsFor('srl_port', walkToDepth: false)),
        isFalse,
      );
    });

    test('synchronizer filter: reporting every SRL is caught', () {
      expect(
        srl.srlMixedOracle(
          srl.findingsFor('srl_mixed', onlySynchronizers: false),
        ),
        isFalse,
      );
    });
  });
}
