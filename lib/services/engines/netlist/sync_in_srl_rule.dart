// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/netlist/iob_flop_rule.dart';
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
// library (Yosys 0.70). So each SRL cell is tied back ([SrlTieBack]), in
// this order:
//
// 1. by its output: the declared names of its output bit, looked up in the
//    design before mapping, give the last flop the SRL holds; from there the
//    chain is walked back through flops on the same clock, as many as the
//    SRL's depth (its address pins plus one);
// 2. by its input, where the output bit has no name (the last stage is an
//    output port, whose name `iopadmap` moves to the `OBUF`): the data input,
//    followed back through buffers (`IBUF`, `BUFG`) to a declared name, is
//    what the first flop read before mapping; from there the chain is walked
//    forward through flops on the same clock that are not flops after
//    mapping, as deep as the SRL;
// 3. by the cell's `src` spans against the flops' own, for a Yosys that
//    keeps RTL spans through techmap;
// 4. not at all: the finding is still made on the SRL cell, naming every
//    synchronizer flop before mapping that is no flop after it and that no
//    tied-back SRL holds.
//
// The finding is on the SRL cell, with the chain's names from the design
// before mapping.

/// How a `netlist/sync-in-srl` finding tied its SRL cell back to the flops
/// before mapping.
enum SrlTieBack {
  /// A declared name on the SRL's output bit.
  output,

  /// The declared name its data input reads, through buffers.
  input,

  /// The cell's RTL `src` spans.
  source,

  /// Nothing survived mapping: the finding names the synchronizer flops that
  /// are no flops after mapping and that no tied-back SRL holds.
  none,
}

/// A technology family the rule knows how to synthesize for.
enum NetlistTargetFamily {
  /// AMD Xilinx, synthesized with `synth_xilinx`.
  xilinx(
    'xilinx',
    'synth_xilinx',
    <String>{
      'SRL16',
      'SRL16_1',
      'SRL16E',
      'SRL16E_1',
      'SRLC16',
      'SRLC16_1',
      'SRLC16E',
      'SRLC16E_1',
      'SRLC32E',
    },
    FlopPrimitives.xilinx,
    <String>{'IBUF', 'IBUFG', 'OBUF', 'BUFG', 'BUFH', 'BUF'},
  );

  const NetlistTargetFamily(
    this.id,
    this.synthCommand,
    this.srlCells,
    this.flopCells,
    this.bufferCells,
  );

  /// How the project setting spells it.
  final String id;

  /// The Yosys synthesis command.
  final String synthCommand;

  /// The family's shift-register LUT cell types. Yosys 0.70 maps to
  /// `SRL16E` and `SRLC32E`; the rest are the family's other SRL
  /// primitives, which a design can instantiate.
  final Set<String> srlCells;

  /// The family's flop cells, which synthesis maps a flop it keeps to (the
  /// same table `netlist/iob-flop` reads hand-instantiated flops by).
  final Map<String, FlopPrimitivePins> flopCells;

  /// The family's one-input buffers (input `I`, output `O`) that synthesis
  /// puts between a port or a clock and the logic: a wire for tying back.
  final Set<String> bufferCells;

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
    required this.tieBack,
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

  /// Every flop the SRL holds, first first, synchronizer stage or not; for
  /// [SrlTieBack.none], the same as [stages].
  final List<String> chain;

  /// How the SRL was tied back to the flops before mapping.
  final SrlTieBack tieBack;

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

  /// The most buffers a tie-back follows from an SRL pin to a declared
  /// name: an `IBUF` then a `BUFG` is two.
  static const int maxBufferHops = 4;

  /// The findings for [mapped], the top module after [family]'s synthesis,
  /// against [premap], the same design before mapping, whose synchronizer
  /// flops are [synchronizers] (`CdcDomainAnalysis.analyze` over [premap]).
  ///
  /// [matchByName], [matchByInput], [walkToDepth], [onlySynchronizers] and
  /// [reportUntied] exist for the mutation proof only; every caller leaves
  /// them at their defaults.
  static List<SyncInSrlFinding> findings({
    required Module premap,
    required Module mapped,
    required List<CdcSynchronizerFlop> synchronizers,
    required NetlistTargetFamily family,
    @visibleForTesting bool matchByName = true,
    @visibleForTesting bool matchByInput = true,
    @visibleForTesting bool walkToDepth = true,
    @visibleForTesting bool onlySynchronizers = true,
    @visibleForTesting bool reportUntied = true,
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
    // Before mapping: bit -> the flops whose D reads it, by their Q bit.
    final dReadersOf = <int, List<int>>{};
    for (final MapEntry(key: qBit, value: (cell, i)) in flopOf.entries) {
      final d = cell.connections['D'];
      if (d == null || i >= d.length) continue;
      final input = d[i];
      if (input is NetBit) (dReadersOf[input.netId] ??= <int>[]).add(qBit);
    }
    final stageOf = <int, CdcSynchronizerFlop>{
      for (final s in synchronizers)
        for (final b in s.bits) b: s,
    };

    // After mapping: each buffer's input by its output, and its outputs by
    // its input (the netlist reader keeps no port directions; a buffer's
    // pins are `I` and `O`).
    final bufferInOf = <int, BitRef>{};
    final bufferOutOf = <int, List<int>>{};
    for (final cell in mapped.cells.values) {
      if (!family.bufferCells.contains(cell.type)) continue;
      final i = cell.connections['I'];
      final o = cell.connections['O'];
      if (i == null || o == null || i.isEmpty || o.isEmpty) continue;
      final (a, y) = (i.first, o.first);
      if (y is! NetBit) continue;
      bufferInOf[y.netId] = a;
      if (a is NetBit) (bufferOutOf[a.netId] ??= <int>[]).add(y.netId);
    }

    // The names a flop after mapping is known by: its Q bit's, and those of
    // the buffers it drives (an output port's name sits on its `OBUF`).
    final survivingNames = <String>{};
    for (final cell in mapped.cells.values) {
      if (!family.flopCells.containsKey(cell.type)) continue;
      for (final ref in cell.connections['Q'] ?? const <BitRef>[]) {
        if (ref is! NetBit) continue;
        final queue = <int>[ref.netId];
        final seen = <int>{ref.netId};
        while (queue.isNotEmpty && seen.length <= maxBufferHops + 1) {
          final bit = queue.removeLast();
          survivingNames.addAll(afterNames.namesOf(bit));
          for (final out in bufferOutOf[bit] ?? const <int>[]) {
            if (seen.add(out)) queue.add(out);
          }
        }
      }
    }
    // Whether the flop before mapping that drives [bit] is no flop after it:
    // none of its names is a mapped flop's.
    bool absorbed(int bit) =>
        !beforeNames.namesOf(bit).any(survivingNames.contains);

    // The bit before mapping that a mapped bit is: its own declared name,
    // else the one its driving buffer's input has, through buffers.
    int? tiedBack(List<BitRef>? refs) {
      if (refs == null || refs.isEmpty) return null;
      var current = refs.first;
      for (var hop = 0; hop <= maxBufferHops; hop++) {
        if (current is! NetBit) return null;
        for (final key in afterNames.namesOf(current.netId)) {
          final bit = beforeNames.bitNamed(key);
          if (bit != null) return bit;
        }
        final input = bufferInOf[current.netId];
        if (input == null) return null;
        current = input;
      }
      return null;
    }

    int? clockOf(int bit) {
      final clk = flopOf[bit]!.$1.connections['CLK'];
      if (clk == null || clk.isEmpty) return null;
      final ref = clk.first;
      return ref is NetBit ? ref.netId : null;
    }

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
    // SRL cells no link tied back, and the bits the tied ones hold.
    final untied = <(String, Cell, int?)>[];
    final claimed = <int>{};
    final cellNames = mapped.cells.keys.toList()..sort();
    for (final name in cellNames) {
      final cell = mapped.cells[name]!;
      if (!family.srlCells.contains(cell.type)) continue;
      final depth = _depth(cell);

      // The flops before mapping the SRL holds, last first.
      final held = <int>[];
      var tieBack = SrlTieBack.output;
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
      if (held.isEmpty && matchByInput) {
        // The output has no name: what the data input reads, through
        // buffers, is what the first flop read. Each flop reading it on the
        // SRL's clock that is no flop after mapping starts a chain, walked
        // forward while exactly one such flop reads the last.
        final source = tiedBack(cell.connections['D']);
        if (source != null) {
          tieBack = SrlTieBack.input;
          final clock = tiedBack(cell.connections['CLK']);
          final limit = walkToDepth ? (depth ?? maxWalk) : 1;
          for (final start in dReadersOf[source] ?? const <int>[]) {
            if (!absorbed(start)) continue;
            if (clock != null && clockOf(start) != clock) continue;
            final walked = <int>[start];
            var current = start;
            while (walked.length < limit) {
              final next = <int>[
                for (final n in dReadersOf[current] ?? const <int>[])
                  if (absorbed(n) &&
                      !walked.contains(n) &&
                      _sameClock(flopOf[n]!.$1, flopOf[current]!.$1))
                    n,
              ];
              if (next.length != 1) break;
              walked.add(next.single);
              current = next.single;
            }
            for (final b in walked.reversed) {
              if (!held.contains(b)) held.add(b);
            }
          }
        }
      }
      if (held.isEmpty) {
        // No name survived: the cell's own `src` spans against the flops'.
        tieBack = SrlTieBack.source;
        final spans = _spans(cell.attributes['src']);
        if (spans.isNotEmpty) {
          for (final MapEntry(key: bit, value: (flop, _)) in flopOf.entries) {
            if (_spans(flop.attributes['src']).any(spans.contains)) {
              held.add(bit);
            }
          }
        }
      }
      if (held.isEmpty) {
        untied.add((name, cell, depth));
        continue;
      }
      claimed.addAll(held);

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
          tieBack: tieBack,
          depth: depth,
          span: declared ?? stageOf[firstStage]?.span,
        ),
      );
    }

    // An SRL nothing tied back is still a finding when a synchronizer flop
    // went missing in mapping and no tied-back SRL holds it: silence would
    // be the wrong answer.
    if (reportUntied && untied.isNotEmpty) {
      final missing = <CdcSynchronizerFlop>[
        for (final s in synchronizers)
          if (s.bits.any((b) => absorbed(b) && !claimed.contains(b))) s,
      ];
      if (missing.isNotEmpty) {
        final names = List<String>.unmodifiable(missing.map((s) => s.name));
        final first = missing.first;
        final span =
            CdcSourceSpan.parse(beforeNames.sourceOf(first.name)) ?? first.span;
        for (final (name, cell, depth) in untied) {
          out.add(
            SyncInSrlFinding(
              cell: name,
              cellType: cell.type,
              stages: names,
              chain: names,
              tieBack: SrlTieBack.none,
              depth: depth,
              span: span,
            ),
          );
        }
        out.sort((a, b) => a.cell.compareTo(b.cell));
      }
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
