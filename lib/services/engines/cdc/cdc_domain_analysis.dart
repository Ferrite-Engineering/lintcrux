// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:math' show min;

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/services/engines/cdc/cdc_clock_resolver.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:meta/meta.dart';

/// Renders a clock net name for a human reader.
///
/// Yosys names a generated clock after the cell that produced it, and that
/// name carries the full source path:
///
///     $and$/Users/me/proj/rtl/soc/clocking.v:24$1_Y
///
/// Fine as an identifier, unusable in a sentence — it lands in the middle of
/// every crossing message, and on a real tree the paths are long enough to
/// bury the part the reader needs. The file and line inside it are the useful
/// part, though: they point at the RTL that made the clock. Keep those, drop
/// the rest.
///
/// A source-declared name (`clk_a`, `div2`) is already what the engineer
/// called it and passes through untouched.
String humanCdcClockName(String raw) {
  if (!raw.startsWith(r'$')) return raw;
  final m = RegExp(r'([^/\\$]+\.s?v):(\d+)').firstMatch(raw);
  if (m != null) return 'generated clock (${m.group(1)}:${m.group(2)})';
  return 'generated clock';
}

/// The domains of a summary as one readable list.
///
/// Domains that share a name are different clocks when they are different
/// bits of one multi-bit net: a packed struct of clocks, say, which the
/// netlist names once for all its bits. Printed by name alone they read as
/// the same clock repeated. So a name shared by a few domains carries each
/// domain's bit (`clk_bus[3]`), and a name shared by [groupFrom] or more is
/// collapsed to one entry with a count (`clk_bus: 30 bits`) so the list stays
/// readable. A name that appears once is printed as it always was.
String cdcDomainListLabel(
  Iterable<CdcClockDomain> domains, {
  int groupFrom = 4,
}) {
  final byName = <String, List<CdcClockDomain>>{};
  for (final d in domains) {
    byName.putIfAbsent(humanCdcClockName(d.clockName), () => []).add(d);
  }
  final entries = <String>[];
  for (final MapEntry(key: name, value: group) in byName.entries) {
    if (group.length >= groupFrom) {
      final allBits = group.every((d) => d.bitIndex != null);
      entries.add('$name: ${group.length} ${allBits ? 'bits' : 'domains'}');
    } else {
      for (final d in group) {
        final bit = d.bitIndex;
        entries.add(group.length > 1 && bit != null ? '$name[$bit]' : name);
      }
    }
  }
  return entries.join(', ');
}

/// A clock domain: one clock and the registers it drives.
@immutable
class CdcClockDomain {
  /// Creates a domain.
  const CdcClockDomain({
    required this.domainKey,
    required this.clockName,
    required this.registerPaths,
    this.bitIndex,
  });

  /// Opaque key from the [CdcClockResolver]. Two registers share a domain iff
  /// they share this key — the open-core resolver makes it the clock net bit,
  /// the Pro resolver makes it the root of the traced clock tree.
  final Object domainKey;

  /// Best-effort human name for the clock.
  final String clockName;

  /// Hierarchical paths of the registers this clock drives.
  final List<String> registerPaths;

  /// Which bit of its net the clock is, counting from the least significant
  /// bit, when that net is wider than one bit; `null` for a clock on a net of
  /// its own. Several domains can share a [clockName] and differ only here:
  /// they are the bits of one packed bus of clocks.
  final int? bitIndex;

  @override
  String toString() =>
      'CdcClockDomain($clockName, ${registerPaths.length} registers)';
}

/// How a crossing is (or is not) protected.
enum CdcSyncKind {
  /// No recognized synchronizer.
  none,

  /// A two-flop synchronizer chain in the destination domain.
  twoFlop,

  /// Three or more flops in series. Same protection, more MTBF margin.
  multiFlop,

  /// A two-flop chain with combinational logic between the flops, which
  /// defeats the MTBF the chain exists to provide.
  comboInSync,

  /// A bus whose bits are each independently two-flop synchronized. Every bit
  /// is individually safe and the bus as a whole is **not** — see
  /// [CdcCrossing.isUnsafe].
  perBitSyncBus,

  /// A data bus qualified by a separately-synchronized handshake. Safe: the
  /// bus is stable by the time the qualifier arrives.
  handshakeQualified,

  /// A gray-coded pointer crossing, the async-FIFO idiom. Safe: only one bit
  /// changes per step, so a mis-sampled value is always adjacent-in-time
  /// rather than arbitrary.
  grayCoded,

  /// The crossing is between clocks the user declared synchronous, so it is
  /// not an asynchronous crossing at all.
  declaredSynchronous,

  /// A crossing the user has reviewed and accepted, through the
  /// [CdcDomainAnalysis.reviewedCrossing] hook. Safe by declaration rather
  /// than by structure: the classifier found no protection, and the reason
  /// the user gave travels with the crossing as [CdcCrossing.reviewReason] so
  /// the finding stays visible as a note instead of vanishing.
  reviewed,
}

/// Answers whether the user has reviewed and accepted a crossing, and why.
///
/// Called for every crossing the classifier found unprotected, with the
/// source and destination clock names as the resolver names them and the
/// crossing net's human name ([CdcCrossing.netName], `null` when it has
/// none). Returns the reason the crossing was accepted, or `null` when it was
/// not reviewed and the classifier's answer stands.
///
/// Open core has no source for such a declaration and leaves the hook unset.
/// The Pro overlay answers from the `waive:` rules of its `cdc.yaml`.
typedef CdcReviewedCrossingLookup =
    String? Function({
      required String sourceClock,
      required String destClock,
      String? netName,
    });

/// One clock-domain crossing.
@immutable
class CdcCrossing {
  /// Creates a crossing.
  const CdcCrossing({
    required this.sourceRegisterPath,
    required this.destRegisterPath,
    required this.sourceClock,
    required this.destClock,
    required this.width,
    required this.syncKind,
    this.sourceSpan,
    this.destSpan,
    this.netName,
    this.reviewReason,
  });

  /// The register whose Q drives the crossing.
  final String sourceRegisterPath;

  /// The register that samples it in another domain.
  final String destRegisterPath;

  /// Source clock name.
  final String sourceClock;

  /// Destination clock name.
  final String destClock;

  /// Number of bits crossing together.
  ///
  /// **The field the multi-bit rule turns on.** A single bit crossing
  /// unsynchronized risks metastability; a *bus* crossing unsynchronized risks
  /// incoherence — the destination latching a mix of old and new bits, a value
  /// that never existed in the source domain. The second is the more expensive
  /// bug and the harder one to find in simulation, which is why width is
  /// carried rather than derived later.
  final int width;

  /// How the crossing is protected.
  final CdcSyncKind syncKind;

  /// Where the source register was written, when Yosys recorded it.
  final CdcSourceSpan? sourceSpan;

  /// Where the destination register was written. This is the position a
  /// finding reports, because the destination is where the unsafe sample
  /// happens and where a fix goes.
  final CdcSourceSpan? destSpan;

  /// The crossing net's human name, when one exists.
  final String? netName;

  /// Why the user accepted this crossing, when [syncKind] is
  /// [CdcSyncKind.reviewed]; `null` for every other kind.
  final String? reviewReason;

  /// Whether this crossing is unprotected.
  ///
  /// [CdcSyncKind.perBitSyncBus] counts as unsafe **on purpose**, and it is the
  /// one entry here that surprises people. Synchronizing a bus one bit at a
  /// time looks like the careful thing to do and is the classic wrong fix: each
  /// bit resolves independently, so bits that changed together in the source
  /// domain can land in different destination cycles and the receiver sees a
  /// value that never existed. It is more dangerous than an unsynchronized bus
  /// because it looks correct in review and the metastability warnings all go
  /// away.
  bool get isUnsafe => switch (syncKind) {
    CdcSyncKind.twoFlop ||
    CdcSyncKind.multiFlop ||
    CdcSyncKind.handshakeQualified ||
    CdcSyncKind.grayCoded ||
    CdcSyncKind.declaredSynchronous ||
    CdcSyncKind.reviewed => false,
    CdcSyncKind.none ||
    CdcSyncKind.comboInSync ||
    CdcSyncKind.perBitSyncBus => true,
  };

  /// Copy with replaced fields.
  CdcCrossing copyWith({CdcSyncKind? syncKind, String? reviewReason}) =>
      CdcCrossing(
        sourceRegisterPath: sourceRegisterPath,
        destRegisterPath: destRegisterPath,
        sourceClock: sourceClock,
        destClock: destClock,
        width: width,
        syncKind: syncKind ?? this.syncKind,
        sourceSpan: sourceSpan,
        destSpan: destSpan,
        netName: netName,
        reviewReason: reviewReason ?? this.reviewReason,
      );

  @override
  String toString() =>
      'CdcCrossing($sourceRegisterPath[$sourceClock] -> '
      '$destRegisterPath[$destClock], ${width}b, ${syncKind.name})';
}

/// Result of one CDC pass.
@immutable
class CdcAnalysisResult {
  /// Creates a result.
  const CdcAnalysisResult({
    required this.domains,
    required this.crossings,
    this.diagnostics = const <String>[],
  });

  /// Recovered clock domains, in discovery order.
  final List<CdcClockDomain> domains;

  /// Every crossing found between two distinct domains.
  final List<CdcCrossing> crossings;

  /// Non-fatal notes — an unnamed clock, a register whose clock could not be
  /// resolved. Surfaced rather than dropped: a CDC tool that quietly analysed
  /// less than the whole design is worse than one that says so.
  final List<String> diagnostics;
}

/// A register, reduced to what CDC analysis needs.
@immutable
class CdcRegister {
  /// Creates a register record.
  const CdcRegister({
    required this.path,
    required this.domainKey,
    required this.clockBit,
    required this.dBits,
    required this.qBits,
    this.span,
    this._dataInputs,
  });

  /// Cell instance path.
  final String path;

  /// Domain key from the resolver.
  final Object domainKey;

  /// The raw net bit driving `CLK`, before domain resolution.
  final int clockBit;

  /// Net bits reaching `D`.
  final List<int> dBits;

  /// Net bits driven by `Q`.
  final List<int> qBits;

  /// Where the register was written.
  final CdcSourceSpan? span;

  final List<int?>? _dataInputs;

  /// For each bit of `D`, in order (so position `i` sets `Q` bit `i`), the
  /// net bit whose value the register takes on a clock edge once its own
  /// synchronous reset and enable multiplexers are seen through; `null` where
  /// that value is a constant.
  ///
  /// The CDC elaboration runs `proc` and no `opt`, so a synchronous reset or
  /// a clock enable is not a `$sdff` or `$dffe` cell but a `$mux` in front of
  /// a plain `$dff`: `D = rst ? 0 : (en ? x : Q)`. Read literally, the
  /// register's input is the multiplexer's output, so a synchronizer stage
  /// with a reset seemed to feed a multiplexer rather than the next stage,
  /// and a value behind two multiplexers was not traced back to its source
  /// at all. [CdcDomainAnalysis] sees through a multiplexer only when one of
  /// its data inputs is a constant or this register's own output and its
  /// output reaches nothing but this register; the selects are kept as
  /// sources of the register too, so a crossing that drives a reset or an
  /// enable is still a crossing.
  ///
  /// When not supplied (a register built by hand), this is [dBits] position
  /// by position.
  List<int?> get dataInputs =>
      _dataInputs ??
      <int?>[
        for (var i = 0; i < qBits.length; i++)
          if (i < dBits.length) dBits[i] else null,
      ];

  CdcRegister _withDataInputs(List<int?> inputs) => CdcRegister(
    path: path,
    domainKey: domainKey,
    clockBit: clockBit,
    dBits: dBits,
    qBits: qBits,
    span: span,
    dataInputs: inputs,
  );
}

/// One stage of a synchronizer chain: a register, and which of its `Q` bits
/// hold the value travelling down the chain.
///
/// The bits matter because a stage is not always a whole register. A
/// synchronizer written as a vector shift, `sync <= {sync[0], async_in}`, is
/// one register cell whose bit 0 is the first stage and bit 1 the second.
@immutable
class CdcSyncStage {
  /// Creates a stage.
  const CdcSyncStage(this.register, this.bits);

  /// The register holding the stage.
  final CdcRegister register;

  /// The `Q` bits of [register] that make up the stage.
  final Set<int> bits;

  @override
  String toString() => 'CdcSyncStage(${register.path}, $bits)';
}

/// The step from one synchronizer stage to the next, as
/// [CdcClassificationContext.nextStage] finds it.
@immutable
class CdcSyncStep {
  /// Creates a step.
  const CdcSyncStep(this.stage, {required this.combinational});

  /// The stage the value reaches.
  final CdcSyncStage stage;

  /// Whether the value passes through combinational logic on the way, which
  /// defeats the settling time a synchronizer exists to provide.
  final bool combinational;
}

/// Everything the classifier needs to reason about the receiving side.
@immutable
class CdcClassificationContext {
  /// Creates a context.
  const CdcClassificationContext({
    required this.module,
    required this.registers,
    required this.driverOf,
    required this.combSources,
    required this.destination,
    required this.source,
    required this.width,
    this.readersOf = const <int, Set<String>>{},
    this.portBits = const <int>{},
    this.capturedBits,
  });

  /// The module under analysis.
  final Module module;

  /// Every register, by cell path.
  final Map<String, CdcRegister> registers;

  /// Net bit -> the register path driving it.
  final Map<int, String> driverOf;

  /// Net bit -> the net bits feeding the combinational cell that drives it.
  ///
  /// Read-only: the output bits of one cell share a single set.
  final Map<int, Set<int>> combSources;

  /// The register sampling the crossing.
  final CdcRegister destination;

  /// The register driving it.
  final CdcRegister source;

  /// How many bits cross together.
  final int width;

  /// Net bit -> the cell paths that read it as an input.
  ///
  /// This is what makes "is this a synchronizer?" answerable. A two-flop chain's
  /// first stage exists *only* to feed the second; a flop whose output is also
  /// read by anything else is a captured value in use, not a sync stage. Without
  /// fan-out the two are structurally identical and the classifier cannot tell
  /// them apart — see [BasicCdcSyncClassifier].
  final Map<int, Set<String>> readersOf;

  /// Net bits that reach a module port.
  ///
  /// A port is a reader the cell list cannot show: the value leaves the module,
  /// so the flop driving it is observable from outside and cannot be a private
  /// synchronizer stage.
  final Set<int> portBits;

  /// The bits of [destination]'s `Q` that take the crossing's value: those
  /// whose input [source] reaches. `null` (a context built by hand) means
  /// every bit of the destination.
  final Set<int>? capturedBits;

  /// The stage the crossing's value lands in: [destination], at
  /// [capturedBits].
  CdcSyncStage get captureStage =>
      CdcSyncStage(destination, capturedBits ?? destination.qBits.toSet());

  /// The synchronizer stage after [stage], or `null` when the value it holds
  /// goes nowhere a synchronizer would take it.
  ///
  /// The next stage is, in order:
  ///
  /// * another register in the same domain whose input (seen through its
  ///   reset and enable multiplexers, [CdcRegister.dataInputs]) is one of
  ///   [stage]'s bits, or is computed from one of them by one level of logic
  ///   ([CdcSyncStep.combinational]); registers named in [skip] are passed
  ///   over;
  /// * the same register, when a bit of it takes its input from one of
  ///   [stage]'s bits: a synchronizer written as a vector shift.
  ///
  /// Either way [stage]'s bits must be read by the next stage's register and
  /// by nothing else (see [isDedicatedStage]): a captured value that is also
  /// in use elsewhere is not a synchronizer stage, and the crossing behind it
  /// is still unprotected.
  CdcSyncStep? nextStage(
    CdcSyncStage stage, {
    Set<String> skip = const <String>{},
  }) {
    final current = stage.register;
    final bits = stage.bits;
    bool reads(int? bit) => bit != null && bits.contains(bit);
    bool computesFrom(int? bit) =>
        bit != null && (combSources[bit]?.any(bits.contains) ?? false);
    Set<int> qWhere(CdcRegister r, bool Function(int index, int? input) test) {
      final inputs = r.dataInputs;
      return <int>{
        for (var j = 0; j < inputs.length && j < r.qBits.length; j++)
          if (test(j, inputs[j])) r.qBits[j],
      };
    }

    for (final r in registers.values) {
      if (r.path == current.path || skip.contains(r.path)) continue;
      if (r.domainKey != current.domainKey) continue;
      // Checked with `any` before anything is built: this runs over every
      // register for every crossing.
      if (r.dataInputs.any(reads)) {
        if (!_readOnlyBy(bits, r.path)) continue;
        return CdcSyncStep(
          CdcSyncStage(r, qWhere(r, (_, input) => reads(input))),
          combinational: false,
        );
      }
      if (r.dataInputs.any(computesFrom)) {
        if (!_readOnlyBy(bits, r.path)) continue;
        return CdcSyncStep(
          CdcSyncStage(r, qWhere(r, (_, input) => computesFrom(input))),
          combinational: true,
        );
      }
    }
    // A vector shift: the value moves to another bit of the same register.
    final shifted = qWhere(
      current,
      (j, input) => reads(input) && !bits.contains(current.qBits[j]),
    );
    if (shifted.isNotEmpty && _readOnlyBy(bits, current.path)) {
      return CdcSyncStep(
        CdcSyncStage(current, shifted),
        combinational: false,
      );
    }
    return null;
  }

  /// Whether [stage]'s output exists solely to feed [next].
  ///
  /// The question every synchronizer-recognising classifier has to answer
  /// before it calls a chain a chain. A staging flop is private by definition;
  /// one whose value is also read by a datapath, or leaves the module, is a
  /// captured value in use and the crossing behind it is still unprotected.
  ///
  /// Conservative when fan-out was not supplied: returns `true`, so a context
  /// built by hand behaves as it did before this existed rather than silently
  /// reclassifying.
  bool isDedicatedStage(CdcRegister stage, CdcRegister next) =>
      _readOnlyBy(stage.qBits, next.path);

  /// Whether every one of [bits] is read by the register at [path] alone and
  /// reaches no port. A read through one of that register's own reset or
  /// enable multiplexers counts as a read by the register
  /// ([CdcRegister.dataInputs]); a read as a multiplexer's select does not.
  bool _readOnlyBy(Iterable<int> bits, String path) {
    if (readersOf.isEmpty && portBits.isEmpty) return true;
    for (final bit in bits) {
      if (portBits.contains(bit)) return false;
      for (final reader in readersOf[bit] ?? const <String>{}) {
        if (reader != path) return false;
      }
    }
    return true;
  }
}

/// Recognizes what protects a crossing, if anything.
///
/// Open core recognizes the two-flop chain, combinational logic inside it,
/// gray-coded pointers and the per-bit-synchronized bus: each is a
/// correctness finding, and without them a correct asynchronous FIFO is
/// reported as an error while the classic wrong fix for a bus passes in
/// silence. The Pro classifier adds the idioms that need more than the
/// netlist: N-flop chains and handshake qualification from a `cdc.yaml`.
@immutable
// A strategy interface, not a callback. The Pro implementation carries parsed
// constraints and a handshake index as state and is selected at
// registry-construction time; a bare function type could express neither, and
// collapsing it would put the tier seam somewhere less obvious.
abstract class CdcSyncClassifier {
  /// Const constructor for subclasses.
  const CdcSyncClassifier();

  /// Classifies the protection on one crossing.
  CdcSyncKind classify(CdcClassificationContext context);
}

/// The open-core classifier: two-flop chains, combinational logic in them,
/// gray-coded pointers and the per-bit-synchronized bus.
///
/// **A synchronizer stage is a flop whose output is dedicated to the next
/// stage.** That requirement is the whole correctness of this class, and
/// leaving it out is not a missing refinement — it inverts the answer. "Some
/// same-domain flop reads `dest.Q`" describes a two-flop synchronizer and it
/// equally describes ordinary RTL registering a value it just captured, which
/// is one of the most common shapes in any design. Without the dedication
/// check, this:
///
/// ```verilog
/// always @(posedge clk_b) captured <= data_bus;   // unsynchronized crossing
/// always @(posedge clk_b) scratch  <= captured;   // ordinary downstream use
/// ```
///
/// reports the crossing as a protected two-flop chain — a **false clean on a
/// real hazard**, which is the one outcome a CDC tool may never produce. The
/// same gap made a crossing whose captured value fed any combinational logic
/// report as `comboInSync`, replacing "this bus crosses with no synchronizer"
/// with a different and much less alarming finding.
///
/// Two further idioms are recognized because each is a correctness finding
/// rather than a refinement. A gray-coded pointer is the asynchronous-FIFO
/// idiom; without recognizing it a correct FIFO's pointer crossing is reported
/// as an unsynchronized bus. A bus synchronized one bit at a time is the
/// classic wrong fix, recognized in order to be *rejected*: synchronizing a bus
/// bit by bit looks careful, silences every metastability warning, and is more
/// dangerous than leaving the bus alone, because the bits resolve independently
/// and the receiver can latch a value that never existed in the source domain.
/// A tool that merely stopped complaining about it would be actively harmful.
///
/// Subclasses reuse [looksGrayCoded], [isPerBitSynchronized] and
/// [netNamesOf]; the Pro classifier does, around its own chain walk.
class BasicCdcSyncClassifier extends CdcSyncClassifier {
  /// Creates the classifier.
  const BasicCdcSyncClassifier();

  @override
  CdcSyncKind classify(CdcClassificationContext context) {
    // One step from the stage the crossing lands in. A direct, dedicated
    // second stage (another register, or the next bit of a vector shift) is a
    // two-flop chain. Reached only through combinational logic, the MTBF is
    // gone. Both need the first stage dedicated to the second; otherwise this
    // is a captured value feeding a datapath and the crossing itself is the
    // finding.
    final step = context.nextStage(context.captureStage);
    // No chain, gray-named or not. Gray coding keeps a bus coherent (one bit
    // changes per step); it does nothing about metastability, so a gray
    // pointer captured by a single flop is as unsafe as any other bus.
    if (step == null) return CdcSyncKind.none;
    if (step.combinational) return CdcSyncKind.comboInSync;
    // Per-bit before gray would reject every correct asynchronous FIFO as the
    // classic wrong fix; a gray-coded pointer is synchronized bit by bit on
    // purpose and is safe because only one bit changes per step.
    if (looksGrayCoded(context)) return CdcSyncKind.grayCoded;
    // A multi-bit bus whose bits are EACH separately synchronized. Every bit
    // is individually protected, which is exactly why this is dangerous:
    // there is no per-bit warning left to notice, and the incoherence is a
    // property of the bus that no per-bit analysis can see.
    if (context.width > 1 && isPerBitSynchronized(context)) {
      return CdcSyncKind.perBitSyncBus;
    }
    return CdcSyncKind.twoFlop;
  }

  /// Whether every bit of a multi-bit crossing has its own chain.
  ///
  /// The test is deliberately structural rather than name-based: count the
  /// destination-domain registers that sample this crossing's bits and feed a
  /// second register in the same domain. When that count matches the crossing
  /// width, the design has one synchronizer per bit and no coordination
  /// between them.
  @protected
  bool isPerBitSynchronized(CdcClassificationContext context) {
    final source = context.source;
    var synchronizedBits = 0;
    for (final bit in source.qBits) {
      for (final r in context.registers.values) {
        if (r.domainKey != context.destination.domainKey) continue;
        if (!r.dataInputs.contains(bit)) continue;
        final hasSecondStage = context.registers.values.any(
          (s) =>
              s.path != r.path &&
              s.domainKey == r.domainKey &&
              s.dataInputs.any(r.qBits.contains),
        );
        if (hasSecondStage) synchronizedBits++;
        break;
      }
    }
    return synchronizedBits >= context.width && context.width > 1;
  }

  /// Whether the crossing net looks like a gray-coded pointer.
  ///
  /// **Named-based, and flagged as such because it is the weakest inference
  /// here.** A structural gray-code proof means showing that at most one bit
  /// changes between successive values, which is a sequential property the
  /// netlist alone does not carry — it needs either formal reasoning or a
  /// trace. The `gray` naming convention is near-universal in async-FIFO code
  /// (`wptr_gray`, `rd_ptr_gray`, `gray_next`), so matching it recovers the
  /// common case cheaply.
  ///
  /// It is a *heuristic that suppresses a warning*, which is the dangerous
  /// direction, so it is deliberately narrow: the name must contain `gray` as a
  /// word-ish token rather than as any substring. A design that names a net
  /// `grayscale_out` and crosses it unsynchronized still gets reported.
  @protected
  bool looksGrayCoded(CdcClassificationContext context) {
    for (final name in netNamesOf(context)) {
      final lower = name.toLowerCase();
      if (RegExp(r'(^|[_\W])gray([_\W]|$)').hasMatch(lower)) return true;
    }
    return false;
  }

  /// The source-level names of the nets the crossing's source register drives.
  @protected
  Set<String> netNamesOf(CdcClassificationContext context) {
    final bits = context.source.qBits.toSet();
    return <String>{
      for (final entry in context.module.nets.entries)
        if (!entry.key.startsWith(r'$'))
          if (entry.value.bits.any(
            (b) => b is NetBit && bits.contains(b.netId),
          ))
            entry.key,
    };
  }
}

/// Recovers clock domains from an elaborated netlist and enumerates the
/// crossings between them.
///
/// **Deliberately structural, and deliberately bounded in open core.** The two
/// decisions that determine whether a CDC tool is usable — what counts as a
/// clock, and what counts as a synchronizer — are delegated to
/// [CdcClockResolver] and [CdcSyncClassifier] so the analysis itself never
/// branches on licence tier. Open core supplies the pessimistic pair: every
/// distinct clock net is its own asynchronous domain, and only the two-flop
/// chain is recognized as protection.
///
/// Saying that plainly matters more here than in most analyses. A CDC tool that
/// flags five thousand crossings on a chip, of which four thousand nine hundred
/// are fine, teaches engineers to ignore it — and takes the rest of the suite's
/// credibility with it. The honest bounded version ships first on purpose.
class CdcDomainAnalysis {
  /// Creates an analysis.
  const CdcDomainAnalysis({
    this.clockResolver = const LiteralCdcClockResolver(),
    this.classifier = const BasicCdcSyncClassifier(),
    this.reviewedCrossing,
  });

  /// How registers are grouped into domains, and which pairs are asynchronous.
  final CdcClockResolver clockResolver;

  /// How the receiving side is recognized.
  final CdcSyncClassifier classifier;

  /// Which unprotected crossings the user has reviewed and accepted, or
  /// `null` when none can be.
  ///
  /// Asked after the classifier, and only for a crossing it left unsafe: a
  /// crossing that is already protected needs no acceptance, and relabelling
  /// it would hide the more informative structural answer. A match turns the
  /// crossing into [CdcSyncKind.reviewed] carrying the reason, so the engine
  /// reports it as a note rather than an error and it stays in the table.
  ///
  /// This hook, and not the classifier, is where a review belongs: the
  /// classifier sees registers and net bits, while a review names the two
  /// clocks and the crossing net, which the analysis has in hand only here.
  final CdcReviewedCrossingLookup? reviewedCrossing;

  /// Yosys register primitives. `$dff` family plus the async-reset variants;
  /// the sync-reset `$sdff*` family carries the same `CLK` port, and so does
  /// the async-load `$aldff*` family, which is how the yosys-slang frontend
  /// writes a flop with an asynchronous reset.
  static bool isRegister(String cellType) =>
      cellType.startsWith(r'$dff') ||
      cellType.startsWith(r'$adff') ||
      cellType.startsWith(r'$aldff') ||
      cellType.startsWith(r'$sdff');

  /// [module] with every `$buf` cell removed and the nets on either side of
  /// it merged.
  ///
  /// A buffer is a wire. The yosys-slang frontend writes one wherever a value
  /// passes through a port of an instance, so after `flatten` a two-flop
  /// synchronizer instantiated as its own module reads `Q -> $buf -> D`.
  /// Left in, the buffer is the only reader of the first stage, the stage no
  /// longer feeds the second one directly, and a correct synchronizer reports
  /// as an unprotected crossing. Every reference to a buffer's output bit is
  /// rewritten to the bit that drives its input, through chains of buffers,
  /// in cell connections, ports and net names alike, so the analysis sees
  /// the netlist the built-in frontend writes for the same RTL.
  ///
  /// Returns [module] itself when it has no buffer.
  static Module withoutBuffers(Module module) {
    final aliasOf = <int, BitRef>{};
    for (final cell in module.cells.values) {
      if (cell.type != r'$buf') continue;
      final a = cell.connections['A'] ?? const <BitRef>[];
      final y = cell.connections['Y'] ?? const <BitRef>[];
      for (var i = 0; i < y.length && i < a.length; i++) {
        final out = y[i];
        if (out is NetBit) aliasOf[out.netId] = a[i];
      }
    }
    if (aliasOf.isEmpty) return module;

    BitRef resolve(BitRef bit) {
      var current = bit;
      // A buffer loop has no driver to land on; stop where it closes rather
      // than spin.
      final seen = <int>{};
      while (current is NetBit && seen.add(current.netId)) {
        final next = aliasOf[current.netId];
        if (next == null) break;
        current = next;
      }
      return current;
    }

    List<BitRef> rewrite(List<BitRef> bits) => <BitRef>[
      for (final bit in bits) resolve(bit),
    ];

    return module.copyWith(
      cells: <String, Cell>{
        for (final entry in module.cells.entries)
          if (entry.value.type != r'$buf')
            entry.key: entry.value.copyWith(
              connections: <String, List<BitRef>>{
                for (final c in entry.value.connections.entries)
                  c.key: rewrite(c.value),
              },
            ),
      },
      ports: <String, Port>{
        for (final entry in module.ports.entries)
          entry.key: entry.value.copyWith(bits: rewrite(entry.value.bits)),
      },
      nets: <String, Net>{
        for (final entry in module.nets.entries)
          entry.key: entry.value.copyWith(bits: rewrite(entry.value.bits)),
      },
    );
  }

  /// Analyses [topModuleName] within [netlist].
  CdcAnalysisResult analyze(NetlistModel netlist, {String? topModuleName}) {
    final elaborated = topModuleName != null
        ? netlist.modules[topModuleName]
        : netlist.topModule;
    if (elaborated == null) {
      return const CdcAnalysisResult(
        domains: <CdcClockDomain>[],
        crossings: <CdcCrossing>[],
        diagnostics: <String>['no top module to analyze'],
      );
    }
    final module = withoutBuffers(elaborated);

    final diagnostics = <String>[];
    final netNames = _netNamesByBit(module);
    final bitIndexOf = _bitIndexByBit(module, netNames);

    // ── Step 1: registers, and the clock each is driven by ────────────────
    final registers = <String, CdcRegister>{};
    for (final entry in module.cells.entries) {
      final cell = entry.value;
      if (!isRegister(cell.type)) continue;
      final clkBits = bitsOf(cell.connections['CLK']);
      if (clkBits.isEmpty) {
        diagnostics.add('${entry.key}: register with no CLK connection');
        continue;
      }
      registers[entry.key] = CdcRegister(
        path: entry.key,
        clockBit: clkBits.first,
        domainKey: clockResolver.domainKeyFor(clkBits.first, module),
        dBits: bitsOf(cell.connections['D']),
        qBits: bitsOf(cell.connections['Q']),
        span: CdcSourceSpan.parse(cell.attributes['src']),
      );
    }

    // ── Step 2: partition into domains ────────────────────────────────────
    final byDomain = <Object, List<String>>{};
    final clockBitFor = <Object, int>{};
    for (final r in registers.values) {
      byDomain.putIfAbsent(r.domainKey, () => <String>[]).add(r.path);
      clockBitFor.putIfAbsent(r.domainKey, () => r.clockBit);
    }
    final domains =
        <CdcClockDomain>[
          for (final e in byDomain.entries)
            CdcClockDomain(
              domainKey: e.key,
              clockName: clockResolver.domainNameFor(e.key, netNames),
              registerPaths: List.unmodifiable(e.value..sort()),
              bitIndex: e.key is int ? bitIndexOf[e.key] : null,
            ),
        ]..sort((a, b) {
          final byName = a.clockName.compareTo(b.clockName);
          return byName != 0
              ? byName
              : (a.bitIndex ?? -1).compareTo(b.bitIndex ?? -1);
        });

    if (domains.length < 2) {
      // One domain cannot cross itself. Reported rather than silently empty so
      // a user who expected two clocks learns their design elaborated to one.
      diagnostics.add(
        'only ${domains.length} clock domain(s) found, so no crossings are '
        'possible',
      );
      return CdcAnalysisResult(
        domains: domains,
        crossings: const <CdcCrossing>[],
        diagnostics: diagnostics,
      );
    }

    // ── Step 3: which register drives each net bit ────────────────────────
    final driverOf = <int, String>{};
    for (final r in registers.values) {
      for (final bit in r.qBits) {
        driverOf[bit] = r.path;
      }
    }

    // Combinational fan-in: a bit driven by a non-register cell resolves back
    // to whatever registers feed that cell. One level of indirection, after
    // Step 3b has seen through each register's own reset and enable
    // multiplexers, covers what `proc` leaves behind without turning this into
    // a general cone walk, which belongs to NetCrux.
    //
    // Every output bit of a cell shares ONE set of that cell's inputs, and a
    // bit driven by more than one cell gets a merged copy, so the sets are
    // read-only once built. A set per output bit cost outputs x inputs
    // entries per cell: a 3200-bit `$mux` in OpenTitan earlgrey alone made
    // twenty million, and the design as a whole half a billion (13 GB).
    final combSources = <int, Set<int>>{};
    // Each `$mux` output bit, with its cell and position, and the bits more
    // than one cell drives: what the reset and enable multiplexers in front
    // of a register are recognized by (Step 3b).
    final muxBits = <int, (String, int)>{};
    final multiDriven = <int>{};
    for (final entry in module.cells.entries) {
      final cell = entry.value;
      if (isRegister(cell.type)) continue;
      final outputs = <int>[];
      final inputs = <int>[];
      for (final c in cell.connections.entries) {
        final bits = bitsOf(c.value);
        // Yosys names combinational outputs Y / Q; everything else is an input.
        if (c.key == 'Y' || c.key == 'Q') {
          outputs.addAll(bits);
        } else {
          inputs.addAll(bits);
        }
      }
      if (outputs.isEmpty) continue;
      final shared = inputs.toSet();
      for (final o in outputs) {
        final existing = combSources[o];
        if (existing != null) multiDriven.add(o);
        combSources[o] = existing == null
            ? shared
            : <int>{...existing, ...shared};
      }
      if (cell.type == r'$mux') {
        final y = cell.connections['Y'] ?? const <BitRef>[];
        for (var i = 0; i < y.length; i++) {
          final bit = y[i];
          if (bit is NetBit) muxBits[bit.netId] = (entry.key, i);
        }
      }
    }

    // Fan-out: who reads each bit. Needed to tell a synchronizer stage from a
    // captured value in use — see [BasicCdcSyncClassifier]. CLK and reset
    // inputs are excluded deliberately: a flop sharing the clock net is not a
    // reader of the crossing, and counting it would mark every stage
    // non-dedicated and undo the two-flop recognition entirely.
    const clockAndResetPorts = <String>{
      'CLK',
      'ARST',
      'SRST',
      'RST',
      'CLR',
      'PRE',
      'SET',
      'EN',
      // The async-load flop's reset: the load enable and the value loaded.
      'ALOAD',
      'AD',
    };
    final readersOf = <int, Set<String>>{};
    for (final entry in module.cells.entries) {
      for (final c in entry.value.connections.entries) {
        if (c.key == 'Y' || c.key == 'Q') continue;
        if (clockAndResetPorts.contains(c.key)) continue;
        for (final bit in bitsOf(c.value)) {
          readersOf.putIfAbsent(bit, () => <String>{}).add(entry.key);
        }
      }
    }
    final portBits = <int>{
      for (final port in module.ports.values)
        if (port.direction != PortDirection.input) ...bitsOf(port.bits),
    };

    // ── Step 3b: see through each register's reset and enable muxes ───────
    //
    // Without `opt`, `if (rst) q <= 0; else if (en) q <= d;` is
    // `D = rst ? 0 : (en ? d : q)`, two `$mux` cells in front of a `$dff`.
    // Read literally, the register's input is a multiplexer output: a
    // synchronizer stage with a reset feeds a multiplexer instead of the
    // next stage, so a correct synchronizer reported as a crossing, and a
    // source two multiplexers back was out of reach of the one level of
    // logic Step 4 resolves through, so a real crossing went unreported. See
    // [CdcRegister.dataInputs] for which multiplexers are seen through.
    final controlInputs = <String, List<List<int>>>{};
    // Multiplexer -> position -> the register it was seen through for.
    final transparent = <String, Map<int, String>>{};
    for (final r in registers.values.toList()) {
      final d = module.cells[r.path]?.connections['D'] ?? const <BitRef>[];
      if (d.length != r.qBits.length) continue;
      final inputs = List<int?>.filled(d.length, null);
      List<List<int>>? controls;
      for (var k = 0; k < d.length; k++) {
        var current = d[k];
        var reader = r.path;
        final selects = <int>[];
        for (var depth = 0; depth < _maxControlMuxes; depth++) {
          if (current is! NetBit) break;
          final bit = current.netId;
          final mux = muxBits[bit];
          if (mux == null || multiDriven.contains(bit)) break;
          if (driverOf.containsKey(bit) || portBits.contains(bit)) break;
          // The multiplexer's output must reach this register alone.
          final readers = readersOf[bit];
          if (readers == null || readers.length != 1) break;
          if (readers.first != reader) break;
          final (name, i) = mux;
          final cell = module.cells[name]!;
          final a = cell.connections['A'];
          final b = cell.connections['B'];
          if (a == null || b == null || i >= a.length || i >= b.length) break;
          bool holds(BitRef ref) => ref is! NetBit || ref.netId == r.qBits[k];
          final BitRef next;
          if (holds(a[i])) {
            next = b[i];
          } else if (holds(b[i])) {
            next = a[i];
          } else {
            break;
          }
          (transparent[name] ??= <int, String>{})[i] = r.path;
          selects.addAll(bitsOf(cell.connections['S']));
          reader = name;
          current = next;
        }
        inputs[k] = current is NetBit ? current.netId : null;
        if (selects.isNotEmpty) {
          (controls ??= List<List<int>>.filled(
            d.length,
            const <int>[],
          ))[k] = selects;
        }
      }
      registers[r.path] = r._withDataInputs(inputs);
      if (controls != null) controlInputs[r.path] = controls;
    }
    // A read through a multiplexer seen through for a register is that
    // register's read, so a synchronizer stage behind the next stage's reset
    // multiplexer is still dedicated to it. A select stays the multiplexer's
    // read: a stage that drives a reset or an enable is in use, not a stage.
    for (final MapEntry(key: name, value: positions) in transparent.entries) {
      final cell = module.cells[name]!;
      final a = cell.connections['A'] ?? const <BitRef>[];
      final b = cell.connections['B'] ?? const <BitRef>[];
      final kept = <int>{...bitsOf(cell.connections['S'])};
      for (var i = 0; i < a.length; i++) {
        if (positions.containsKey(i)) continue;
        kept.addAll(bitsOf(<BitRef>[a[i], if (i < b.length) b[i]]));
      }
      for (final MapEntry(key: i, value: register) in positions.entries) {
        for (final bit in bitsOf(<BitRef>[a[i], b[i]])) {
          final readers = readersOf[bit];
          if (readers == null) continue;
          if (!kept.contains(bit)) readers.remove(name);
          readers.add(register);
        }
      }
    }

    // ── Step 4: enumerate crossings ───────────────────────────────────────
    final crossings = <CdcCrossing>[];
    for (final dest in registers.values) {
      // Group the source registers feeding this register's D by domain, so an
      // 8-bit bus crossing produces ONE finding of width 8 rather than eight
      // findings of width 1. That distinction is the whole multi-bit story.
      //
      // Per source register: the destination bits it reaches, and the source
      // bits it reaches them from. The width is the smaller of the two: a
      // one-bit source copied into two destination bits (`{x, x}`, or a
      // multiplexer whose outputs all list every input) is a one-bit
      // crossing, not a bus.
      final positionsBySource = <String, List<int>>{};
      final bitsBySource = <String, Set<int>>{};
      final netNameFor = <String, String>{};
      final inputs = dest.dataInputs;
      final controls = controlInputs[dest.path];
      for (var k = 0; k < inputs.length; k++) {
        final reached = <String>{};
        void reach(int bit) {
          for (final srcBit in _resolveSourceBits(bit, driverOf, combSources)) {
            final src = driverOf[srcBit]!;
            final srcReg = registers[src];
            if (srcReg == null) continue;
            if (!clockResolver.isAsynchronous(
              CdcDomainQuery(
                sourceKey: srcReg.domainKey,
                destKey: dest.domainKey,
                module: module,
                netNames: netNames,
              ),
            )) {
              continue;
            }
            reached.add(src);
            (bitsBySource[src] ??= <int>{}).add(srcBit);
            // Name the crossing after the net leaving the SOURCE register, not
            // the destination's D bit. After `proc` the D bit is the output of
            // the reset/enable mux the pass just built — an internal net whose
            // only name is a `$`-prefixed one, which the filter below then
            // drops, so every crossing in a design written with a reset came
            // out "unnamed". The source's Q is the wire the user declared.
            final name = _preferredName(srcReg.qBits, netNames);
            if (name != null) netNameFor.putIfAbsent(src, () => name);
          }
        }

        final data = inputs[k];
        if (data != null) reach(data);
        if (controls != null) controls[k].forEach(reach);
        for (final src in reached) {
          (positionsBySource[src] ??= <int>[]).add(k);
        }
      }

      for (final e in positionsBySource.entries) {
        final srcReg = registers[e.key]!;
        final width = min(e.value.length, bitsBySource[e.key]!.length);
        var crossing = CdcCrossing(
          sourceRegisterPath: e.key,
          destRegisterPath: dest.path,
          sourceClock: clockResolver.domainNameFor(
            srcReg.domainKey,
            netNames,
          ),
          destClock: clockResolver.domainNameFor(dest.domainKey, netNames),
          width: width,
          sourceSpan: srcReg.span,
          destSpan: dest.span,
          netName: netNameFor[e.key],
          syncKind: classifier.classify(
            CdcClassificationContext(
              module: module,
              registers: registers,
              driverOf: driverOf,
              combSources: combSources,
              destination: dest,
              source: srcReg,
              width: width,
              readersOf: readersOf,
              portBits: portBits,
              capturedBits: <int>{
                for (final k in e.value)
                  if (k < dest.qBits.length) dest.qBits[k],
              },
            ),
          ),
        );
        // A review is asked about the clock and net NAMES, which exist only
        // here, and only for a crossing the classifier left unprotected: an
        // accepted hazard becomes a reviewed crossing, a protected one keeps
        // the structural answer that explains it.
        final review = reviewedCrossing;
        if (review != null && crossing.isUnsafe) {
          final reason = review(
            sourceClock: crossing.sourceClock,
            destClock: crossing.destClock,
            netName: crossing.netName,
          );
          if (reason != null) {
            crossing = crossing.copyWith(
              syncKind: CdcSyncKind.reviewed,
              reviewReason: reason,
            );
          }
        }
        crossings.add(crossing);
      }
    }

    crossings.sort((a, b) => a.destRegisterPath.compareTo(b.destRegisterPath));

    return CdcAnalysisResult(
      domains: domains,
      crossings: List.unmodifiable(crossings),
      diagnostics: List.unmodifiable(diagnostics),
    );
  }

  /// How many reset and enable multiplexers in front of one register bit
  /// Step 3b sees through. A register written in one `always` block has one
  /// per `if` level; the bound only stops a pathological chain.
  static const int _maxControlMuxes = 16;

  /// The register output bits driving [bit], directly or through one level
  /// of logic.
  static Iterable<int> _resolveSourceBits(
    int bit,
    Map<int, String> driverOf,
    Map<int, Set<int>> combSources,
  ) {
    if (driverOf.containsKey(bit)) return <int>[bit];
    return <int>[
      for (final upstream in combSources[bit] ?? const <int>{})
        if (driverOf.containsKey(upstream)) upstream,
    ];
  }

  /// The name a user would recognise for the net carrying [bits], if any.
  static String? _preferredName(List<int> bits, Map<int, String> netNames) {
    for (final bit in bits) {
      final name = netNames[bit];
      if (name != null && !name.startsWith(r'$')) return name;
    }
    return null;
  }

  /// Net bit id → the name of the net carrying it.
  ///
  /// One bit typically carries several names after `flatten` — the top-level
  /// wire, each instance's port alias, and the `$flatten\…` internals — and
  /// which one is kept decides whether a finding reads `data` or reads
  /// "unnamed". Taking the first (the old `putIfAbsent`) meant taking whichever
  /// Yosys happened to emit first, and `$`-prefixed names sort ahead of real
  /// ones, so the generated name usually won and was then discarded as
  /// unusable. Preference order: a top-level name, then any declared name, then
  /// a generated one.
  static Map<int, String> _netNamesByBit(Module module) {
    final out = <int, String>{};
    void offer(int bit, String name) {
      final existing = out[bit];
      if (existing == null || _nameRank(name) < _nameRank(existing)) {
        out[bit] = name;
      }
    }

    for (final entry in module.nets.entries) {
      for (final bit in entry.value.bits) {
        if (bit is NetBit) offer(bit.netId, entry.key);
      }
    }
    // Ports win outright: a port name is the one the reader definitely wrote.
    for (final entry in module.ports.entries) {
      for (final bit in entry.value.bits) {
        if (bit is NetBit) out[bit.netId] = entry.key;
      }
    }
    return out;
  }

  /// For each net bit named by [netNames] on a net wider than one bit, its
  /// position in that net. Bits on single-bit nets are absent.
  static Map<int, int> _bitIndexByBit(
    Module module,
    Map<int, String> netNames,
  ) {
    final out = <int, int>{};
    void visit(String name, List<BitRef> bits) {
      if (bits.length < 2) return;
      for (var i = 0; i < bits.length; i++) {
        final bit = bits[i];
        if (bit is NetBit && netNames[bit.netId] == name) {
          out.putIfAbsent(bit.netId, () => i);
        }
      }
    }

    for (final entry in module.nets.entries) {
      visit(entry.key, entry.value.bits);
    }
    for (final entry in module.ports.entries) {
      visit(entry.key, entry.value.bits);
    }
    return out;
  }

  /// Lower is better. Generated names last, hierarchical aliases in between.
  static int _nameRank(String name) {
    if (name.startsWith(r'$')) return 2;
    return name.contains('.') ? 1 : 0;
  }

  /// Net bit ids on a connection, ignoring constants.
  static List<int> bitsOf(List<BitRef>? refs) => <int>[
    if (refs != null)
      for (final r in refs)
        if (r is NetBit) r.netId,
  ];
}
