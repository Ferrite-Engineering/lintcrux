// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';
import 'package:path/path.dart' as p;

// Mutation proof for what `netlist/initial-value` leaves out (standing rule
// 8): each exclusion is replaced by a deliberately broken variant and the
// oracle, lintcrux#71's three findings on `plant` plus a netlist with a
// subroutine local, must reject it. The real code passes the same oracle.
//
// - The init and automatic filters are rule predicates, swapped for broken
//   ones through the rule's test parameters. Their inputs (an all-x init, a
//   hidden `$func$` wire) are written by hand: the Yosys 0.69 recordings in
//   PROVENANCE.md produce neither, so these two filters are defensive.
// - Memory contents are left out by the reader's shape: it collects
//   netnames with an `init` and never a memory or a `$meminit` cell. The
//   mutant is a reader that also records each `$meminit` cell's memory as a
//   wire, built here from the recorded plant netlist's own cells.
//
// The oracle's expected values come from the issue and from the Yosys JSON
// format (a `$` name or `hide_name: 1` is a name Yosys made), not from the
// rule's output.

const _fixture = 'test/fixtures/systemverilog/netlist_initial_value';
const _plantJson = 'plant.proc.json';

/// [scan] plus a wire for every memory a `$meminit` cell of [netlistPath]
/// fills: what a reader that took memory contents for initial values would
/// return.
InitialValueScan _withMemoriesAsWires(
  InitialValueScan scan,
  String netlistPath,
) {
  final doc =
      jsonDecode(File(netlistPath).readAsStringSync()) as Map<String, dynamic>;
  final extra = <ScannedInitWire>[];
  final modules = doc['modules'] as Map<String, dynamic>;
  for (final MapEntry(key: module, value: body) in modules.entries) {
    final cells = (body as Map<String, dynamic>)['cells'] as Map? ?? const {};
    for (final cell in cells.values.cast<Map<String, dynamic>>()) {
      final type = cell['type'] as String;
      if (!type.startsWith(r'$meminit')) continue;
      final params = cell['parameters'] as Map<String, dynamic>;
      final memid = (params['MEMID'] as String).replaceFirst(r'\', '');
      final src = (cell['attributes'] as Map<String, dynamic>?)?['src'];
      extra.add(
        ScannedInitWire(
          module: module,
          name: memid,
          init: '1',
          src: src is String ? src : null,
        ),
      );
    }
  }
  return InitialValueScan(
    wires: <ScannedInitWire>[...scan.wires, ...extra],
    instancePaths: scan.instancePaths,
  );
}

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
  instancePaths: <String, String>{'m': 'm'},
);

bool _subroutineOracle(List<InitialValueFinding> findings) =>
    findings.length == 1 && findings.single.signal == 'acc';

void main() {
  final plant = const InitialValueReader().readFile(
    File(p.join(_fixture, _plantJson)),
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
      instancePaths: plant.instancePaths,
    );
    expect(_plantOracle(InitialValueRule.findings(withX)), isTrue);
    expect(
      _plantOracle(InitialValueRule.findings(withX, definedInit: (_) => true)),
      isFalse,
    );
  });

  test('memory exclusion: a reader that records memory contents as wires '
      'is caught', () {
    final mutant = _withMemoriesAsWires(plant, p.join(_fixture, _plantJson));
    // The recording has the issue's two ROMs as `$meminit` cells, so the
    // mutant has something to add.
    expect(
      mutant.wires.length - plant.wires.length,
      greaterThanOrEqualTo(2),
    );
    expect(
      mutant.wires.map((w) => w.name),
      containsAll(<String>['rom', 'rom2']),
    );
    expect(_plantOracle(InitialValueRule.findings(mutant)), isFalse);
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
