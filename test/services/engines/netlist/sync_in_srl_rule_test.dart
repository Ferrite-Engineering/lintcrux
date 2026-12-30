// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io';

import 'package:crux_netlist/crux_netlist.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/sync_in_srl_rule.dart';
import 'package:path/path.dart' as p;

// `netlist/sync-in-srl` over the netlists one real Yosys 0.70 run wrote
// before and after `synth_xilinx` (see the fixture's PROVENANCE.md). The
// expected answers are lintcrux#63's table and a reading of the RTL:
//
// - iob_srl: the ASYNC_REG chain `s1..s3` (declared on line 21) maps to one
//   SRL16E of depth 3: one finding naming s1, s2 and s3.
// - srl_mixed: `m1` and `m2` are the two-flop synchronizer of the crossing
//   from `src_q` (clk_a) into clk_b, which the CDC analysis recognises
//   without ASYNC_REG; with `m3` they map to one SRL16E of depth 3: one
//   finding naming m1 and m2. The 4-deep `sh` is a plain shift register in
//   an SRL16E of its own: no finding.
// - srl_port: the ASYNC_REG stages `s1`, `s2` (declared on line 7) and the
//   output port `q` as the third flop map to one SRL16E of depth 3. The
//   SRL's output bit has no name (the port's name is on its OBUF), so it is
//   tied back by its data input, the port `a` through its IBUF: one finding
//   naming s1 and s2.

const _fixture = 'test/fixtures/systemverilog/netlist_mapped';

NetlistModel _read(String file, String top) => const CdcNetlistReader(
  keepNetSource: true,
).readFile(File(p.join(_fixture, file)), topModule: top);

/// The rule's inputs for [design], as the netlist engine builds them.
({Module premap, Module mapped, List<CdcSynchronizerFlop> synchronizers})
inputsFor(String design) {
  final premap = _read('$design.flat.json', design);
  final mapped = _read('$design.mapped.json', design);
  return (
    premap: premap.modules[design]!,
    mapped: mapped.modules[design]!,
    synchronizers: const CdcDomainAnalysis()
        .analyze(premap, topModuleName: design)
        .synchronizerFlops,
  );
}

List<SyncInSrlFinding> findingsFor(
  String design, {
  bool matchByName = true,
  bool matchByInput = true,
  bool walkToDepth = true,
  bool onlySynchronizers = true,
  bool reportUntied = true,
  Set<String> stripped = const <String>{},
}) {
  final inputs = inputsFor(design);
  return SyncInSrlRule.findings(
    premap: inputs.premap,
    mapped: withoutNames(inputs.mapped, stripped),
    synchronizers: inputs.synchronizers,
    family: NetlistTargetFamily.xilinx,
    matchByName: matchByName,
    matchByInput: matchByInput,
    walkToDepth: walkToDepth,
    onlySynchronizers: onlySynchronizers,
    reportUntied: reportUntied,
  );
}

/// [module] with the nets and ports called [names] removed: a mapped
/// netlist in which Yosys kept fewer names.
Module withoutNames(Module module, Set<String> names) => names.isEmpty
    ? module
    : module.copyWith(
        nets: <String, Net>{
          for (final e in module.nets.entries)
            if (!names.contains(e.key)) e.key: e.value,
        },
        ports: <String, Port>{
          for (final e in module.ports.entries)
            if (!names.contains(e.key)) e.key: e.value,
        },
      );

/// srl_port with the input port's name gone too, so neither the SRL's
/// output nor its input ties it back, and its `src` names only the techmap
/// library.
const Set<String> srlPortUntied = <String>{'a'};

/// lintcrux#63 case 4: s1..s3 in one SRL16E, at s1's declaration, tied back
/// by the name `s3` the recording keeps on the SRL's output.
bool iobSrlOracle(List<SyncInSrlFinding> findings) =>
    findings.length == 1 &&
    findings.single.cellType == 'SRL16E' &&
    findings.single.stages.join(',') == 's1,s2,s3' &&
    findings.single.tieBack == SrlTieBack.output &&
    findings.single.span?.line == 21;

/// srl_port: s1 and s2 in one SRL16E, at s1's declaration, tied back by the
/// SRL's data input (the recording has no name on its output bit).
bool srlPortOracle(List<SyncInSrlFinding> findings) =>
    findings.length == 1 &&
    findings.single.cellType == 'SRL16E' &&
    findings.single.stages.join(',') == 's1,s2' &&
    findings.single.chain.join(',') == 's1,s2,q' &&
    findings.single.tieBack == SrlTieBack.input &&
    findings.single.span?.line == 7;

/// srl_port with no name left to tie the SRL back: still one finding on the
/// SRL, naming s1 and s2, the synchronizer flops that are no flops after
/// mapping.
bool srlPortUntiedOracle(List<SyncInSrlFinding> findings) =>
    findings.length == 1 &&
    findings.single.cellType == 'SRL16E' &&
    findings.single.stages.toSet().containsAll(<String>{'s1', 's2'}) &&
    findings.single.stages.length == 2 &&
    findings.single.tieBack == SrlTieBack.none;

/// The recognised chain m1, m2 in one SRL16E; the plain `sh` never.
bool srlMixedOracle(List<SyncInSrlFinding> findings) =>
    findings.length == 1 &&
    findings.single.cellType == 'SRL16E' &&
    findings.single.stages.join(',') == 'm1,m2';

void main() {
  group('the synchronizer flops CdcDomainAnalysis exports', () {
    test('iob_srl: s1, s2 and s3, by ASYNC_REG', () {
      final flops = inputsFor('iob_srl').synchronizers;
      expect(flops.map((f) => f.name), <String>['s1', 's2', 's3']);
      expect(flops.every((f) => f.asyncReg), isTrue);
      expect(flops.any((f) => f.inChain), isFalse);
    });

    test('srl_mixed: m1 and m2, the recognised chain, without ASYNC_REG', () {
      final flops = inputsFor('srl_mixed').synchronizers;
      expect(flops.map((f) => f.name).toSet(), <String>{'m1', 'm2'});
      expect(flops.every((f) => f.inChain && !f.asyncReg), isTrue);
    });
  });

  group('iob_srl (lintcrux#63 case 4)', () {
    final findings = findingsFor('iob_srl');

    test('s1..s3 in one SRL16E of depth 3, at s1', () {
      expect(iobSrlOracle(findings), isTrue);
      final f = findings.single;
      expect(f.depth, 3);
      expect(f.chain, <String>['s1', 's2', 's3']);
      expect(f.span?.file, 'iob_srl.sv');
    });
  });

  test('srl_mixed: the recognised chain is a finding, the plain shift '
      'register is not', () {
    final findings = findingsFor('srl_mixed');
    expect(srlMixedOracle(findings), isTrue);
    expect(findings.single.chain, <String>['m1', 'm2', 'm3']);
    expect(findings.single.depth, 3);
  });

  group('srl_port: the last stage is the output port', () {
    test('the recording keeps no name on the SRL output and only the '
        'techmap library in its src', () {
      final mapped = inputsFor('srl_port').mapped;
      final srl = mapped.cells.values.singleWhere((c) => c.type == 'SRL16E');
      final q = srl.connections['Q']!.single as NetBit;
      expect(
        mapped.nets.entries
            .where((e) => !e.key.startsWith(r'$'))
            .where(
              (e) => e.value.bits.any((b) => b is NetBit && b.netId == q.netId),
            ),
        isEmpty,
      );
      expect(srl.attributes['src'], contains('cells_map.v'));
    });

    test('s1 and s2, tied back by the data input through its IBUF', () {
      final findings = findingsFor('srl_port');
      expect(srlPortOracle(findings), isTrue);
      expect(findings.single.depth, 3);
      expect(findings.single.span?.file, 'srl_port.sv');
    });

    test('with no name left at all, the SRL is still reported with the '
        'synchronizer flops mapping removed', () {
      final findings = findingsFor('srl_port', stripped: srlPortUntied);
      expect(srlPortUntiedOracle(findings), isTrue);
      expect(findings.single.span?.line, 7);
    });
  });

  test('an SRL nothing ties back is not blamed for synchronizer flops a '
      'tied-back SRL holds', () {
    // srl_mixed with the plain shift register's names gone: its SRL is tied
    // to nothing, and m1, m2 are held by the SRL tied back by `m3`.
    final findings = findingsFor(
      'srl_mixed',
      stripped: const <String>{'sh', 'q_shift', 'd'},
    );
    expect(srlMixedOracle(findings), isTrue);
    expect(findings.single.tieBack, SrlTieBack.output);
  });

  test('where no name survives, the SRL is tied back by its RTL src', () {
    // Written from the recording: the same mapped iob_srl with the SRL's
    // output net and its input port `a` unnamed, and an RTL span on the
    // cell, the always block that writes s1..s3 (line 22), as a Yosys that
    // keeps `src` through techmap would write it.
    final inputs = inputsFor('iob_srl');
    final mapped = withoutNames(inputs.mapped, const <String>{'a'});
    final srlName = mapped.cells.entries
        .singleWhere((e) => e.value.type == 'SRL16E')
        .key;
    final stripped = mapped.copyWith(
      nets: <String, Net>{
        for (final e in mapped.nets.entries)
          if (e.key != 's3' && e.key != 'q') e.key: e.value,
      },
      ports: <String, Port>{
        for (final e in mapped.ports.entries)
          if (e.key != 'q') e.key: e.value,
      },
      cells: <String, Cell>{
        for (final e in mapped.cells.entries)
          e.key: e.key == srlName
              ? e.value.copyWith(
                  attributes: <String, String>{
                    'src': 'iob_srl.sv:22.3-26.6|/x/share/yosys/xilinx/c.v:1.1',
                  },
                )
              : e.value,
      },
    );
    final findings = SyncInSrlRule.findings(
      premap: inputs.premap,
      mapped: stripped,
      synchronizers: inputs.synchronizers,
      family: NetlistTargetFamily.xilinx,
    );
    expect(findings.single.stages.toSet(), <String>{'s1', 's2', 's3'});
    expect(findings.single.tieBack, SrlTieBack.source);
  });

  test('the family table: Yosys 0.70 maps to SRL16E and SRLC32E', () {
    expect(
      NetlistTargetFamily.xilinx.srlCells,
      containsAll(<String>['SRL16E', 'SRLC32E']),
    );
    expect(NetlistTargetFamily.byId('xilinx'), NetlistTargetFamily.xilinx);
    expect(NetlistTargetFamily.byId('gowin'), isNull);
  });
}
