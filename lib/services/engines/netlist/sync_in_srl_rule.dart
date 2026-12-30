// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/netlist/netlist_bit_names.dart';
import 'package:meta/meta.dart';

// The `netlist/sync-in-srl` rule (lintcrux#63): a synchronizer flop that
// technology mapping packed into a shift-register LUT.
//
// A chain of back-to-back flops on one clock is what a synchronizer is, and
// it is also exactly what a shift-register LUT (Xilinx `SRL16E`, `SRLC32E`)
// implements in one cell. Yosys `synth_xilinx` packs such a chain whether or
// not its nets carry `ASYNC_REG` (YosysHQ/yosys#6567), and the LUT has none
// of a flop's metastability settling, so the synchronizer stops being one.
//
// The rule reads two netlists of one Yosys run: the design before mapping
// (after `flatten; opt_dff; opt_clean`), where `CdcDomainAnalysis` says
// which flops are synchronizer stages ([CdcSynchronizerFlop]), and the
// design after the target family's synthesis, where the SRL cells are.
//
// Mapping keeps names on the nets it keeps, not on the flops it removes:
// the issue's `s1..s3` become one `SRL16E` whose output net is still `s3`,
// and `s1` and `s2` are gone, with a `src` that names only the techmap
// library. So each SRL cell is tied back by name first: the declared names
// of its output bit, looked up in the design before mapping, give the last
// flop the SRL holds; from there the chain is walked back through flops on
// the same clock, as many as the SRL's depth (its address pins plus one).
// Where no name survives, the cell's `src` spans are matched against the
// flops' own. Either way the finding is on the SRL cell, with the chain's
// names from the design before mapping.

/// A technology family the rule knows how to synthesize for.
enum NetlistTargetFamily {
  /// AMD Xilinx, synthesized with `synth_xilinx`.
  xilinx('xilinx', 'synth_xilinx', <String>{
    'SRL16',
    'SRL16_1',
    'SRL16E',
    'SRL16E_1',
    'SRLC16',
    'SRLC16_1',
    'SRLC16E',
    'SRLC16E_1',
    'SRLC32E',
  });

  const NetlistTargetFamily(this.id, this.synthCommand, this.srlCells);

  /// How the project setting spells it.
  final String id;

  /// The Yosys synthesis command.
  final String synthCommand;

  /// The family's shift-register LUT cell types. Yosys 0.70 maps to
  /// `SRL16E` and `SRLC32E`; the rest are the family's other SRL
  /// primitives, which a design can instantiate.
  final Set<String> srlCells;

  /// The family [id] names, or `null`.
  static NetlistTargetFamily? byId(String id) {
    for (final family in values) {
      if (family.id == id) return family;
    }
    return null;
  }
}

/// One `netlist/sync-in-srl` finding: one SRL cell holding synchronizer
/// flops.
@immutable
class SyncInSrlFinding {
  /// Creates the finding.
  const SyncInSrlFinding({
    required this.cell,
    required this.cellType,
    required this.stages,
    required this.chain,
    this.depth,
    this.span,
  });

  /// The SRL cell in the mapped netlist.
  final String cell;

  /// Its type (`SRL16E`).
  final String cellType;

  /// The synchronizer flops it holds, first stage first, by their names in
  /// the design before mapping.
  final List<String> stages;

  /// Every flop the SRL holds, first first, synchronizer stage or not.
  final List<String> chain;

  /// How many flops the SRL implements, from its address pins; `null` for
  /// a variable-length SRL.
  final int? depth;

  /// Where the first synchronizer stage is declared.
  final CdcSourceSpan? span;
}

/// The `netlist/sync-in-srl` rule.
abstract final class SyncInSrlRule {
  /// The most flops a walk back from an SRL's output follows when its
  /// depth is not constant: a cascade of four `SRLC32E` is 128.
  static const int maxWalk = 128;

  /// The findings for [mapped], the top module after [family]'s synthesis,
  /// against [premap], the same design before mapping, whose synchronizer
  /// flops are [synchronizers] (`CdcDomainAnalysis.analyze` over [premap]).
  ///
  /// [matchByName], [walkToDepth] and [onlySynchronizers] exist for the
  /// mutation proof only; every caller leaves them at their defaults.
  static List<SyncInSrlFinding> findings({
    required Module premap,
    required Module mapped,
    required List<CdcSynchronizerFlop> synchronizers,
    required NetlistTargetFamily family,
    @visibleForTesting bool matchByName = true,
    @visibleForTesting bool walkToDepth = true,
    @visibleForTesting bool onlySynchronizers = true,
  }) {
    final before = CdcDomainAnalysis.withoutBuffers(premap);
    final beforeNames = NetlistBitNames(before);
    final afterNames = NetlistBitNames(mapped);

    // The flops before mapping, by the bits their Q drives.
    final flopOf = <int, (Cell, int)>{};
    for (final cell in before.cells.values) {
      if (!CdcDomainAnalysis.isRegister(cell.type)) continue;
      final q = cell.connections['Q'] ?? const <BitRef>[];
      for (var i = 0; i < q.length; i++) {
        final ref = q[i];
        if (ref is NetBit) flopOf[ref.netId] = (cell, i);
      }
    }
    final stageOf = <int, CdcSynchronizerFlop>{
      for (final s in synchronizers)
        for (final b in s.bits) b: s,
    };

    // The flop before mapping whose Q bit drives [bit]'s D, on the same
    // clock: the stage before it in a shift chain.
    int? previous(int bit) {
      final (cell, i) = flopOf[bit]!;
      final d = cell.connections['D'];
      if (d == null || i >= d.length) return null;
      final input = d[i];
      if (input is! NetBit) return null;
      final prior = flopOf[input.netId];
      if (prior == null) return null;
      if (!_sameClock(prior.$1, cell)) return null;
      return input.netId;
    }

    final out = <SyncInSrlFinding>[];
    final cellNames = mapped.cells.keys.toList()..sort();
    for (final name in cellNames) {
      final cell = mapped.cells[name]!;
      if (!family.srlCells.contains(cell.type)) continue;
      final depth = _depth(cell);

      // The flops before mapping the SRL holds, last first.
      final held = <int>[];
      if (matchByName) {
        for (final (pin, tap) in <(String, int?)>[('Q', depth), ('Q31', 32)]) {
          final q = cell.connections[pin];
          if (q == null || q.isEmpty || q.first is! NetBit) continue;
          final out = (q.first as NetBit).netId;
          for (final key in afterNames.namesOf(out)) {
            final bit = beforeNames.bitNamed(key);
            if (bit == null || !flopOf.containsKey(bit)) continue;
            final limit = walkToDepth ? (tap ?? maxWalk) : 1;
            var current = bit;
            final walked = <int>[current];
            while (walked.length < limit) {
              final prior = previous(current);
              if (prior == null || walked.contains(prior)) break;
              walked.add(prior);
              current = prior;
            }
            for (final b in walked) {
              if (!held.contains(b)) held.add(b);
            }
            break;
          }
          if (held.isNotEmpty) break;
        }
      }
      if (held.isEmpty) {
        // No name survived: the cell's own `src` spans against the flops'.
        final spans = _spans(cell.attributes['src']);
        if (spans.isNotEmpty) {
          for (final MapEntry(key: bit, value: (flop, _)) in flopOf.entries) {
            if (_spans(flop.attributes['src']).any(spans.contains)) {
              held.add(bit);
            }
          }
        }
      }
      if (held.isEmpty) continue;

      final firstFirst = held.reversed.toList(growable: false);
      String nameOf(int bit) =>
          beforeNames.flopName(bit) ??
          stageOf[bit]?.name ??
          flopOf[bit]!.$1.name;
      final stages = <String>[
        for (final bit in firstFirst)
          if (!onlySynchronizers || stageOf.containsKey(bit)) nameOf(bit),
      ];
      if (stages.isEmpty) continue;
      final firstStage = firstFirst.firstWhere(
        (b) => !onlySynchronizers || stageOf.containsKey(b),
      );
      final declared = CdcSourceSpan.parse(
        beforeNames.sourceOf(nameOf(firstStage)),
      );
      out.add(
        SyncInSrlFinding(
          cell: name,
          cellType: cell.type,
          stages: List<String>.unmodifiable(stages),
          chain: List<String>.unmodifiable(firstFirst.map(nameOf)),
          depth: depth,
          span: declared ?? stageOf[firstStage]?.span,
        ),
      );
    }
    return out;
  }

  /// How many flops [cell] implements: its constant address plus one, or
  /// `null` when the address is not constant (a variable-length SRL).
  static int? _depth(Cell cell) {
    final List<BitRef> address;
    if (cell.connections['A'] case final List<BitRef> a) {
      address = a;
    } else {
      address = <BitRef>[
        for (var i = 0; i < 4; i++)
          if (cell.connections['A$i'] case final List<BitRef> pin
              when pin.isNotEmpty)
            pin.first
          else
            const ConstantBit(ConstantBitValue.zero),
      ];
    }
    var value = 0;
    for (var i = 0; i < address.length; i++) {
      final bit = address[i];
      if (bit is! ConstantBit) return null;
      switch (bit.value) {
        case ConstantBitValue.one:
          value |= 1 << i;
        case ConstantBitValue.zero:
          break;
        case ConstantBitValue.x || ConstantBitValue.z:
          return null;
      }
    }
    return value + 1;
  }

  /// Whether two flops before mapping share their clock net bit.
  static bool _sameClock(Cell a, Cell b) {
    final ca = a.connections['CLK'];
    final cb = b.connections['CLK'];
    if (ca == null || cb == null || ca.isEmpty || cb.isEmpty) return false;
    final x = ca.first;
    final y = cb.first;
    return x is NetBit && y is NetBit && x.netId == y.netId;
  }

  /// The RTL spans in a `src` attribute (`a.sv:13.3-16.6|b.v:2.1`), leaving
  /// out those in a tool's own library ([CdcSourceSpan.parse] reads none).
  static Set<String> _spans(String? src) => <String>{
    if (src != null)
      for (final part in src.split('|'))
        if (CdcSourceSpan.parse(part.trim()) != null) part.trim(),
  };
}
