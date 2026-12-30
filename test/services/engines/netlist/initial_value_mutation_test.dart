// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:path/path.dart' as p;

// Mutation proof for the three filters of `netlist/initial-value` (standing
// rule 8): each filter is replaced by a deliberately broken variant and the
// oracle, lintcrux#71's three findings on `plant` plus a netlist with a
// subroutine local, must reject it. The real filters pass the same oracle.
//
// The oracle's expected values come from the issue and from the Yosys JSON
// format (a `$` name or `hide_name: 1` is a name Yosys made), not from the
// rule's output.

const _fixture = 'test/fixtures/systemverilog/netlist_initial_value';

/// lintcrux#71: q (line 2), cnt (line 3), flag (line 4), nothing else.
bool _plantOracle(List<InitialValueFinding> findings) {
  final got = {for (final f in findings) f.signal: f.span?.line};
  return got.length == 3 &&
      got['q'] == 2 &&
      got['cnt'] == 3 &&
      got['flag'] == 4;
}

/// A netlist the built-in reader could write for an `initial` block that
/// calls a function with an automatic local: the local is lowered into a
/// hidden `$func$` wire. It is not a signal of the design; `acc` is.
const InitialValueScan _withSubroutineLocal = InitialValueScan(
  wires: <ScannedInitWire>[
    ScannedInitWire(module: 'm', name: 'acc', init: '0011', src: 'm.v:9.15'),
    ScannedInitWire(
      module: 'm',
      name: r'$0\f$func$m.v:10$1.t[3:0]$10',
      init: '0001',
      hidden: true,
      src: 'm.v:10.3-10.20',
    ),
  ],
  memories: <ScannedMemoryContents>[],
  instancePaths: <String, String>{'m': 'm'},
);

bool _subroutineOracle(List<InitialValueFinding> findings) =>
    findings.length == 1 && findings.single.signal == 'acc';

void main() {
  final plant = const InitialValueReader().readFile(
    File(p.join(_fixture, 'plant.proc.json')),
  );

  test('the real filters pass both oracles', () {
    expect(_plantOracle(InitialValueRule.findings(plant)), isTrue);
    expect(
      _subroutineOracle(InitialValueRule.findings(_withSubroutineLocal)),
      isTrue,
    );
  });

  test('init filter: reporting a wire whatever its init is caught', () {
    // Turn the scan into one where every wire Yosys wrote an all-x init for
    // is kept too: the real filter drops it, the mutant reports it.
    final withX = InitialValueScan(
      wires: <ScannedInitWire>[
        ...plant.wires,
        const ScannedInitWire(
          module: 'plant',
          name: 'ok',
          init: 'xxxx',
          src: 'plant.sv:5.15',
        ),
      ],
      memories: plant.memories,
      instancePaths: plant.instancePaths,
    );
    expect(_plantOracle(InitialValueRule.findings(withX)), isTrue);
    expect(
      _plantOracle(InitialValueRule.findings(withX, definedInit: (_) => true)),
      isFalse,
    );
  });

  test('memory filter: reporting memory contents is caught', () {
    expect(
      _plantOracle(
        InitialValueRule.findings(plant, reportMemoryContents: true),
      ),
      isFalse,
    );
  });

  test('automatic filter: reporting a name Yosys made is caught', () {
    expect(
      _subroutineOracle(
        InitialValueRule.findings(
          _withSubroutineLocal,
          designSignal: (_) => true,
        ),
      ),
      isFalse,
    );
  });
}
