// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:math' show min;

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/services/engines/cdc/cdc_async_cone.dart';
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

  /// Combinational logic in front of the destination flop takes inputs from
  /// two or more clock domains that are asynchronous to each other (the
  /// destination's own domain counts). Whatever follows the flop, a gate
  /// whose inputs change on unrelated clocks can glitch, and the flop can
  /// capture a value that neither domain ever drove. Set by
  /// [CdcDomainAnalysis] over the classifier's answer, because it is a
  /// property of the logic in front of the capture, not of what comes after
  /// it. A [handshakeQualified] crossing keeps its declared answer.
  mixedDomainLogic,

  /// A synchronizer ([twoFlop], [multiFlop] or a [grayCoded] chain) whose
  /// first stage takes the crossing through combinational logic, so the
  /// value entering the chain is not a flop output of the source domain. A
  /// gate with more than one input can glitch, and a glitch captured by the
  /// first stage is a pulse the source never sent. A single inverter cannot
  /// glitch: [CdcCrossing.captureLogic] tells the two apart.
  logicBeforeSync,
}

/// What lies between the source register and the destination flop on the
/// path a crossing takes into it.
enum CdcCaptureLogic {
  /// The flop's input is the source register's output, seen through the
  /// flop's own synchronous reset and enable multiplexers.
  none,

  /// One inverter and nothing else: `r <= ~a`.
  inverter,

  /// Any other combinational logic, or the crossing drives the select of
  /// the flop's own reset or enable multiplexer.
  gates,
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

/// Answers whether the user has declared a crossing's synchronizer as
/// intended by a means other than the `ASYNC_REG` attribute.
///
/// Asked for every synchronized crossing, with the same names as
/// [CdcReviewedCrossingLookup]. Strict mode asks for `ASYNC_REG` on every
/// synchronizer stage; a crossing this returns `true` for counts as marked.
/// Open core leaves the hook unset. The Pro overlay answers from the
/// handshakes of its `cdc.yaml`.
typedef CdcDeclaredIntentLookup =
    bool Function({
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
    this.captureLogic = CdcCaptureLogic.none,
    this.mixedClocks = const <String>[],
    this.unmarkedStages = const <String>[],
    this.intentDeclared = false,
    this.destName,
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

  /// What lies between the source register and the destination flop on
  /// this crossing's path, the most of it over the bits that cross.
  final CdcCaptureLogic captureLogic;

  /// For [CdcSyncKind.mixedDomainLogic]: the names of every clock whose
  /// registers feed the mixing logic, sorted, the destination's own included
  /// when it is among them. Empty for every other kind.
  final List<String> mixedClocks;

  /// For a synchronized crossing ([CdcSyncKind.twoFlop],
  /// [CdcSyncKind.multiFlop], [CdcSyncKind.grayCoded],
  /// [CdcSyncKind.logicBeforeSync]): the names of the synchronizer stages
  /// that do not carry the `ASYNC_REG` attribute, in chain order. The stages
  /// are the ones the classifier counted: for a [CdcSyncKind.multiFlop]
  /// chain every stage of it, otherwise the two the chain is recognized by,
  /// the flop the crossing lands in and the one after it. Empty when every
  /// stage is marked, and for every other kind.
  final List<String> unmarkedStages;

  /// Whether the user declared this crossing's synchronizer as intended by
  /// other means than `ASYNC_REG` ([CdcDomainAnalysis.declaredIntent]).
  final bool intentDeclared;

  /// The name of the destination flop's output net, with the bits the
  /// crossing lands in when they are part of a wider net (`q[2]`), or `null`
  /// when the net has only a generated name.
  final String? destName;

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
    CdcSyncKind.perBitSyncBus ||
    CdcSyncKind.mixedDomainLogic ||
    CdcSyncKind.logicBeforeSync => true,
  };

  /// Whether this crossing passes through a synchronizer chain: the kinds
  /// whose stages [unmarkedStages] describes and whose last stage is a
  /// synchronized signal for reconvergence.
  bool get isSynchronized => switch (syncKind) {
    CdcSyncKind.twoFlop ||
    CdcSyncKind.multiFlop ||
    CdcSyncKind.grayCoded ||
    CdcSyncKind.logicBeforeSync => true,
    _ => false,
  };

  /// Copy with replaced fields.
  CdcCrossing copyWith({
    CdcSyncKind? syncKind,
    String? reviewReason,
    List<String>? mixedClocks,
    List<String>? unmarkedStages,
    bool? intentDeclared,
  }) => CdcCrossing(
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
    captureLogic: captureLogic,
    mixedClocks: mixedClocks ?? this.mixedClocks,
    unmarkedStages: unmarkedStages ?? this.unmarkedStages,
    intentDeclared: intentDeclared ?? this.intentDeclared,
    destName: destName,
  );

  @override
  String toString() =>
      'CdcCrossing($sourceRegisterPath[$sourceClock] -> '
      '$destRegisterPath[$destClock], ${width}b, ${syncKind.name})';
}

/// Two or more signals synchronized separately from one clock domain into
/// another and then combined before a flop of the destination domain.
///
/// Each synchronizer settles on its own, so two source signals that changed
/// on the same source edge can arrive one destination cycle apart, and the
/// logic that combines them sees, for a cycle, a combination the source
/// domain never had. A bus synchronized bit by bit is the same hazard in one
/// crossing and is [CdcSyncKind.perBitSyncBus]; the bits of one Gray-coded
/// source count as one signal.
@immutable
class CdcReconvergence {
  /// Creates a reconvergence.
  const CdcReconvergence({
    required this.destRegisterPath,
    required this.sourceClock,
    required this.destClock,
    required this.signals,
    this.destSpan,
    this.destName,
    this.relatedSpans = const <CdcSourceSpan>[],
    this.otherRegisterPaths = const <String>[],
  });

  /// The flop that combines the signals, the first one by source position
  /// when several combine the same set.
  final String destRegisterPath;

  /// Where [destRegisterPath] was written: the position the finding reports.
  final CdcSourceSpan? destSpan;

  /// The name of [destRegisterPath]'s output net, as [CdcCrossing.destName].
  final String? destName;

  /// The clock the signals come from.
  final String sourceClock;

  /// The clock they are synchronized into.
  final String destClock;

  /// The combined source signals, by net name (the source register's path
  /// when its net has only a generated name), sorted.
  final List<String> signals;

  /// Where each synchronizer's first stage was written, then every other
  /// flop that combines the same signals.
  final List<CdcSourceSpan> relatedSpans;

  /// The other flops that combine the same set of signals.
  final List<String> otherRegisterPaths;

  @override
  String toString() =>
      'CdcReconvergence($signals [$sourceClock -> $destClock] at '
      '$destRegisterPath)';
}

/// What asserting an asynchronous control pin does to its flop, as far as
/// the netlist says.
enum CdcAsyncPinRole {
  /// The flop is cleared: a reset (`$adff` resetting to zero, an `$aldff`
  /// loading zero) or the `CLR` pin of a `$dffsr`.
  reset,

  /// The flop is set: an `$adff` resetting to ones, an `$aldff` loading ones,
  /// or the `SET` pin of a `$dffsr`.
  set,

  /// The flop takes a value that is neither all zeros nor all ones, or one
  /// the netlist does not give.
  setOrReset,
}

/// A flop whose asynchronous set, reset or clear is driven by combinational
/// logic rather than straight by a flop or a port.
///
/// A glitch on that logic, two of its inputs changing together, sets or
/// clears the flop at a time no clock edge decides, and nothing filters it.
/// An inverter or a buffer cannot glitch and is allowed; so is logic whose
/// every input but one is a constant, a held test pin included (see
/// [CdcDomainAnalysis.analyze]'s `heldPins`). This is the reading of
/// Vivado's `report_methodology` LUTAR-1: anything but an inverter or a
/// buffer between the first flop or port and the pin, so a clear computed
/// from one register and a port (`rst_n_sync | test_mode`) is reported
/// unless the port is held.
@immutable
class CdcAsyncControlFromLogic {
  /// Creates a record.
  const CdcAsyncControlFromLogic({
    required this.registerPath,
    required this.pin,
    required this.role,
    required this.sources,
    this.netName,
    this.destName,
    this.span,
    this.sourcesTruncated = false,
  });

  /// The flop's cell path.
  final String registerPath;

  /// The Yosys pin: `ARST` (`$adff`), `SET` or `CLR` (`$dffsr`), `ALOAD`
  /// (`$aldff`, which is how yosys-slang writes an asynchronous reset).
  final String pin;

  /// What asserting the pin does.
  final CdcAsyncPinRole role;

  /// The name of the net on the pin (seen back through inverters and
  /// buffers to the first declared name), or `null` when it has only a
  /// generated one.
  final String? netName;

  /// The flops and ports the logic is computed from, by name (an unnamed one
  /// as `null`), sorted, held test pins left out.
  final List<String?> sources;

  /// Whether the walk back from the pin stopped at its bound before it
  /// reached every flop and port: [sources] is then a part of them.
  final bool sourcesTruncated;

  /// The flop's name, as [CdcCrossing.destName].
  final String? destName;

  /// Where the flop was written: the position the finding reports.
  final CdcSourceSpan? span;

  @override
  String toString() =>
      'CdcAsyncControlFromLogic($registerPath.$pin <- $netName $sources)';
}

/// How the analysis decided whether a top-level input is asynchronous.
enum CdcInputHandling {
  /// Named by an `asyncInputs` declaration: asynchronous.
  declared,

  /// Sampled only by first stages of synchronizers: asynchronous.
  inferred,

  /// A constraint file gives it a `set_input_delay -clock`: synchronous.
  constraint,

  /// None of the above: synchronous to the flops that sample it.
  assumed;

  /// Whether the input is treated as asynchronous.
  bool get isAsynchronous => this == declared || this == inferred;
}

/// One pattern declaring top-level inputs asynchronous or synchronous, and
/// where it was written (`asyncInputs`, `cdc.yaml async_inputs`, a constraint
/// file), for the note when it matches nothing.
@immutable
class CdcInputPattern {
  /// Creates a pattern.
  const CdcInputPattern(this.pattern, {this.origin = 'asyncInputs'});

  /// A port name, in which `*` matches any run of characters and `?` any one.
  final String pattern;

  /// Where the pattern was written.
  final String origin;

  /// Whether [port] matches [pattern].
  bool matches(String port) {
    if (!pattern.contains('*') && !pattern.contains('?')) {
      return pattern == port;
    }
    final regex = StringBuffer('^');
    for (final unit in pattern.split('')) {
      regex.write(switch (unit) {
        '*' => '.*',
        '?' => '.',
        _ => RegExp.escape(unit),
      });
    }
    regex.write(r'$');
    return RegExp(regex.toString()).hasMatch(port);
  }
}

/// What a run declares about its top-level inputs, from the project option,
/// the command line, the constraint files and (Pro) `cdc.yaml`.
@immutable
class CdcInputDeclarations {
  /// Creates a set of declarations.
  const CdcInputDeclarations({
    this.asynchronous = const <CdcInputPattern>[],
    this.synchronous = const <CdcInputPattern>[],
    this.synchronousBits = const <String, Set<String>>{},
    this.notes = const <String>[],
  });

  /// Nothing declared.
  static const CdcInputDeclarations none = CdcInputDeclarations();

  /// Patterns naming inputs that are asynchronous.
  final List<CdcInputPattern> asynchronous;

  /// Patterns naming inputs a constraint file gives a
  /// `set_input_delay -clock` on every bit: a port name or glob, `din[*]`
  /// written as `din`, `all_inputs` as `*`.
  final List<CdcInputPattern> synchronous;

  /// Port name -> the indexes a constraint file gives a
  /// `set_input_delay -clock` one by one (`din[3]`). The port is declared
  /// synchronous when every one of its bits is listed, by its declared
  /// range ([declaresSynchronous]).
  final Map<String, Set<String>> synchronousBits;

  /// What could not be read from a declaration, said as analysis notes.
  final List<String> notes;

  /// Whether anything at all is declared, either way.
  bool get declaresAny =>
      asynchronous.isNotEmpty ||
      synchronous.isNotEmpty ||
      synchronousBits.isNotEmpty;

  /// Whether [port] is declared asynchronous.
  bool declaresAsynchronous(String port) =>
      asynchronous.any((p) => p.matches(port));

  /// Whether [port], [width] bits wide, is declared synchronous: a pattern
  /// names it, or a delay is listed on every one of its bits. [positionOf]
  /// maps an index a constraint lists to the bit's position (0 is the least
  /// significant), null when the port has no such bit: the port net's
  /// `Net.positionOf`, which reads its declared range. Without it the
  /// indexes are `0` to `width - 1`.
  bool declaresSynchronous(
    String port,
    int width, {
    int? Function(int index)? positionOf,
  }) {
    if (synchronous.any((p) => p.matches(port))) return true;
    final indexes = synchronousBits[port];
    if (indexes == null) return false;
    final position = positionOf ?? (int i) => i;
    final covered = <int>{
      for (final index in indexes)
        if (int.tryParse(index) case final int i)
          if (position(i) case final int at when at >= 0 && at < width) at,
    };
    return covered.length == width;
  }

  /// These declarations with [other]'s added.
  CdcInputDeclarations merge(CdcInputDeclarations other) =>
      CdcInputDeclarations(
        asynchronous: <CdcInputPattern>[...asynchronous, ...other.asynchronous],
        synchronous: <CdcInputPattern>[...synchronous, ...other.synchronous],
        synchronousBits: <String, Set<String>>{
          for (final key in {
            ...synchronousBits.keys,
            ...other.synchronousBits.keys,
          })
            key: <String>{
              ...?synchronousBits[key],
              ...?other.synchronousBits[key],
            },
        },
        notes: <String>[...notes, ...other.notes],
      );
}

/// One top-level input a flop samples, and how it was treated.
@immutable
class CdcInputPort {
  /// Creates a record.
  const CdcInputPort(this.name, this.handling);

  /// The port name.
  final String name;

  /// How the analysis decided.
  final CdcInputHandling handling;
}

/// Result of one CDC pass.
@immutable
class CdcAnalysisResult {
  /// Creates a result.
  const CdcAnalysisResult({
    required this.domains,
    required this.crossings,
    this.diagnostics = const <String>[],
    this.reconvergences = const <CdcReconvergence>[],
    this.asyncControls = const <CdcAsyncControlFromLogic>[],
    this.heldPins = const <String, int>{},
    this.moduleName,
    this.inputs = const <CdcInputPort>[],
    this.synchronizerFlops = const <CdcSynchronizerFlop>[],
  });

  /// Every flop whose asynchronous set, reset or clear is driven by logic,
  /// in cell-path order. Found in a design of one clock domain too.
  final List<CdcAsyncControlFromLogic> asyncControls;

  /// The test pins held at a constant for this pass, by port name, that are
  /// input ports of the analysed module.
  final Map<String, int> heldPins;

  /// Every top-level input a flop samples (directly or through one level of
  /// logic, into its data input or the select of its own reset or enable
  /// multiplexer), clocks excluded, sorted by name, with how each was
  /// treated.
  final List<CdcInputPort> inputs;

  /// Recovered clock domains, in discovery order.
  final List<CdcClockDomain> domains;

  /// The flops synchronizers are built from, one entry per register, in
  /// register path order: see [CdcSynchronizerFlop]. Filled whether or not
  /// the design has two domains, since an `ASYNC_REG` flop is a
  /// synchronizer stage either way.
  final List<CdcSynchronizerFlop> synchronizerFlops;

  /// Every crossing found between two distinct domains.
  final List<CdcCrossing> crossings;

  /// Every place where separately synchronized signals are combined.
  final List<CdcReconvergence> reconvergences;

  /// The name of the analysed module, or `null` when there was none.
  final String? moduleName;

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

/// A register, or the bits of one, that a synchronizer is built from, as
/// [CdcDomainAnalysis.analyze] recognises synchronizers.
///
/// The one answer to "is this flop a synchronizer stage?" for checks over
/// the same netlist that are not crossings themselves (`netlist/sync-in-srl`
/// asks it of the design before technology mapping), so no second detector
/// can drift from this one. A flop is a stage when a net marks its bits
/// `ASYNC_REG` ([CdcDomainAnalysis.isAsyncRegAttribute]), or when it is a
/// stage of a synchronized crossing's chain: the stages strict mode asks
/// `ASYNC_REG` of ([CdcCrossing.unmarkedStages] walks the same ones).
@immutable
class CdcSynchronizerFlop {
  /// Creates the record.
  const CdcSynchronizerFlop({
    required this.registerPath,
    required this.bits,
    required this.name,
    this.span,
    this.asyncReg = false,
    this.inChain = false,
  });

  /// The register cell.
  final String registerPath;

  /// The register's `Q` bits that are stages.
  final Set<int> bits;

  /// What a finding calls the stage: its declared net (`s1`, `sync[1:0]`),
  /// or [registerPath] when it has only a generated name.
  final String name;

  /// Where the register was written.
  final CdcSourceSpan? span;

  /// Whether every one of [bits] is marked `ASYNC_REG`.
  final bool asyncReg;

  /// Whether any of [bits] is a stage of a recognised synchronizer chain.
  final bool inChain;

  @override
  String toString() => 'CdcSynchronizerFlop($name, $registerPath, $bits)';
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
    this.declaredIntent,
    this.inputDeclarations = CdcInputDeclarations.none,
  });

  /// What the run declares about its top-level inputs. See [analyze] for how
  /// each input is decided.
  final CdcInputDeclarations inputDeclarations;

  /// This analysis with [declarations] in place of [inputDeclarations]: a
  /// plain [CdcDomainAnalysis] with the same resolver, classifier and hooks.
  CdcDomainAnalysis withInputDeclarations(CdcInputDeclarations declarations) =>
      CdcDomainAnalysis(
        clockResolver: clockResolver,
        classifier: classifier,
        reviewedCrossing: reviewedCrossing,
        declaredIntent: declaredIntent,
        inputDeclarations: declarations,
      );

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

  /// Which synchronized crossings the user declared as intended by other
  /// means than `ASYNC_REG`, or `null` when none can be. Asked only for a
  /// crossing that passes through a synchronizer
  /// ([CdcCrossing.isSynchronized]); the answer is
  /// [CdcCrossing.intentDeclared], which strict mode reads.
  final CdcDeclaredIntentLookup? declaredIntent;

  /// Whether a net attribute marks the net's bits as synchronizer stages:
  /// `ASYNC_REG` in any case, with any value but false. Yosys writes
  /// `(* ASYNC_REG = "TRUE" *)` as the string `TRUE` and a bare
  /// `(* ASYNC_REG *)` as the binary integer one.
  static bool isAsyncRegAttribute(String key, String value) {
    if (key.toLowerCase() != 'async_reg') return false;
    final v = value.trim().toLowerCase();
    if (v == 'false' || v == 'no' || v == 'off') return false;
    return !RegExp(r'^0*$').hasMatch(v) || v.isEmpty;
  }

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
  ///
  /// [heldPins] are the project's test pins held at a constant (port name to
  /// 0 or 1, from `testModePins`, `--test-mode` or an SDC
  /// `set_case_analysis`): each is a constant to the asynchronous-control
  /// check, so logic it decides stops counting as logic. A name that is not
  /// an input port of the module is said in a diagnostic, never dropped
  /// silently.
  CdcAnalysisResult analyze(
    NetlistModel netlist, {
    String? topModuleName,
    Map<String, int> heldPins = const <String, int>{},
  }) {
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

    // ── Step 0: asynchronous controls driven by logic ─────────────────────
    //
    // Before the domains, because it is not about crossings: a design with
    // one clock has flops whose clear can glitch too.
    final held = <String, int>{};
    final heldBits = <int, bool>{};
    for (final MapEntry(key: name, :value) in heldPins.entries) {
      final port = module.ports[name];
      if (port == null || port.direction != PortDirection.input) {
        diagnostics.add(
          'the test pin `$name` is not an input port of `${module.name}`, '
          'so it is not held',
        );
        continue;
      }
      held[name] = value;
      for (final bit in bitsOf(port.bits)) {
        heldBits[bit] = value != 0;
      }
    }
    final asyncControls = _asyncControlsFromLogic(
      module,
      heldBits,
      netNames,
      _flopNamesByBit(module),
      diagnostics,
    );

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

    // Net bits a net attribute marks as synchronizer stages (`ASYNC_REG`).
    // Yosys keeps the attribute on the net the RTL declared, not on the
    // flop `proc` builds for it.
    final asyncRegBits = <int>{
      for (final net in module.nets.values)
        if (net.attributes.entries.any(
          (a) => isAsyncRegAttribute(a.key, a.value),
        ))
          ...bitsOf(net.bits),
    };
    // What each flop is called in a finding: its declared net.
    final flopNames = _flopNamesByBit(module);

    // Top-level inputs that are not clocks: each may turn out to be an
    // asynchronous source (Step 3c), so one clock domain no longer means no
    // crossing while there is one.
    final clockBits = <int>{for (final r in registers.values) r.clockBit};
    final inputPorts = <String, List<int>>{
      for (final entry in module.ports.entries)
        if (entry.value.direction != PortDirection.output)
          if (bitsOf(entry.value.bits) case final bits
              when bits.isNotEmpty && !bits.any(clockBits.contains))
            entry.key: bits,
    };
    diagnostics.addAll(inputDeclarations.notes);

    // One domain cannot cross itself. Reported rather than silently empty so
    // a user who expected two clocks learns their design elaborated to one.
    CdcAnalysisResult singleDomain(List<CdcInputPort> inputs) {
      diagnostics.add(
        'only ${domains.length} clock domain(s) found, so no crossings are '
        'possible',
      );
      return CdcAnalysisResult(
        domains: domains,
        crossings: const <CdcCrossing>[],
        diagnostics: diagnostics,
        asyncControls: asyncControls,
        heldPins: Map<String, int>.unmodifiable(held),
        moduleName: module.name,
        inputs: inputs,
        synchronizerFlops: _synchronizerFlops(
          registers,
          asyncRegBits,
          const <CdcSyncStage>[],
          module,
          flopNames,
        ),
      );
    }

    if (domains.length < 2 && inputPorts.isEmpty) {
      diagnostics.addAll(_unmatchedPatternNotes(inputPorts, module.name));
      return singleDomain(const <CdcInputPort>[]);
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
    // An inverter's output bit -> the one bit it inverts: what tells a lone
    // inverter in front of a synchronizer from logic that can glitch.
    final inverterInputOf = <int, int>{};
    // A combinational cell -> its output bits: the forward walk from a
    // synchronizer's output to the flops that combine it (reconvergence).
    final combOutputsOf = <String, List<int>>{};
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
      combOutputsOf[entry.key] = outputs;
      if (cell.type == r'$not' || cell.type == r'$logic_not') {
        final a = cell.connections['A'] ?? const <BitRef>[];
        final y = cell.connections['Y'] ?? const <BitRef>[];
        // `$not` inverts bit by bit; `$logic_not` is an inverter only on a
        // single bit, otherwise it is a reduction.
        if (cell.type == r'$not' || (a.length == 1 && y.length == 1)) {
          for (var i = 0; i < y.length && i < a.length; i++) {
            final out = y[i];
            final input = a[i];
            if (out is NetBit && input is NetBit) {
              inverterInputOf[out.netId] = input.netId;
            }
          }
        }
      }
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

    // ── Step 3c: decide each top-level input; asynchronous ones become
    // sources ────────────────────────────────────────────────────────────
    //
    // An input drives no register, so until it has a domain nothing it
    // reaches is a crossing: an asynchronous `rx` and its synchronizer were
    // invisible. Each bit of an asynchronous input becomes a register-like
    // source in a domain of its own ([CdcAsyncInputDomain]); from here on the
    // analysis treats it as any other register output.
    diagnostics.addAll(_unmatchedPatternNotes(inputPorts, module.name));
    final inputs = _decideInputs(
      inputPorts: inputPorts,
      module: module,
      registers: registers,
      driverOf: driverOf,
      combSources: combSources,
      controlInputs: controlInputs,
      readersOf: readersOf,
      portBits: portBits,
      diagnostics: diagnostics,
    );
    var asyncSources = 0;
    for (final input in inputs) {
      if (!input.handling.isAsynchronous) continue;
      final bits = inputPorts[input.name]!;
      for (var i = 0; i < bits.length; i++) {
        final domain = CdcAsyncInputDomain(
          input.name,
          bits.length == 1 ? null : i,
        );
        final path = 'input:${domain.name.substring('async:'.length)}';
        // A cell named like this would be an escaped identifier no frontend
        // writes for a flop; never replace a real register.
        if (registers.containsKey(path)) continue;
        registers[path] = CdcRegister(
          path: path,
          domainKey: domain,
          clockBit: -1,
          dBits: const <int>[],
          qBits: <int>[bits[i]],
        );
        driverOf[bits[i]] = path;
        asyncSources++;
      }
    }
    if (domains.length < 2 && asyncSources == 0) return singleDomain(inputs);

    bool asynchronous(Object a, Object b) => clockResolver.isAsynchronous(
      CdcDomainQuery(
        sourceKey: a,
        destKey: b,
        module: module,
        netNames: netNames,
      ),
    );

    // The domains feeding one flop pin through logic, when two of them are
    // asynchronous to each other; otherwise null. [sourceBits] are the
    // register bits [_resolveSourceBits] found behind the pin, of every
    // domain, the flop's own included.
    Set<Object>? mixedDomains(List<int> sourceBits) {
      final keys = <Object>{
        for (final b in sourceBits)
          if (registers[driverOf[b]] case final CdcRegister r) r.domainKey,
      };
      if (keys.length < 2) return null;
      final list = keys.toList(growable: false);
      for (var i = 0; i < list.length; i++) {
        for (var j = i + 1; j < list.length; j++) {
          if (asynchronous(list[i], list[j]) ||
              asynchronous(list[j], list[i])) {
            return keys;
          }
        }
      }
      return null;
    }

    // ── Step 4: enumerate crossings ───────────────────────────────────────
    final crossings = <CdcCrossing>[];
    // Each crossing with the context it was classified in, for the
    // reconvergence walk after this step.
    final found = <(CdcCrossing, CdcClassificationContext)>[];
    // The stages of every synchronized crossing's chain.
    final chainStages = <CdcSyncStage>[];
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
      // Per source register: the most logic on its way into this flop, and
      // the domains of any pin it reaches through logic that mixes them.
      final logicBySource = <String, CdcCaptureLogic>{};
      final mixedBySource = <String, Set<Object>>{};
      final inputs = dest.dataInputs;
      final controls = controlInputs[dest.path];
      for (var k = 0; k < inputs.length; k++) {
        final reached = <String>{};
        // [data] is false for the select of the flop's own reset or enable
        // multiplexer: each is a pin of its own, as D is.
        void reach(int bit, {required bool data}) {
          final direct = driverOf.containsKey(bit);
          final sourceBits = _resolveSourceBits(
            bit,
            driverOf,
            combSources,
          ).toList(growable: false);
          // Only logic can mix domains; a register output is one domain.
          final mixing = direct ? null : mixedDomains(sourceBits);
          for (final srcBit in sourceBits) {
            final src = driverOf[srcBit]!;
            final srcReg = registers[src];
            if (srcReg == null) continue;
            if (!asynchronous(srcReg.domainKey, dest.domainKey)) continue;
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
            final logic = data && direct
                ? CdcCaptureLogic.none
                : data &&
                      !multiDriven.contains(bit) &&
                      inverterInputOf[bit] == srcBit
                ? CdcCaptureLogic.inverter
                : CdcCaptureLogic.gates;
            final before = logicBySource[src];
            if (before == null || logic.index > before.index) {
              logicBySource[src] = logic;
            }
            if (mixing != null) {
              (mixedBySource[src] ??= <Object>{}).addAll(mixing);
            }
          }
        }

        final data = inputs[k];
        if (data != null) reach(data, data: true);
        if (controls != null) {
          for (final select in controls[k]) {
            reach(select, data: false);
          }
        }
        for (final src in reached) {
          (positionsBySource[src] ??= <int>[]).add(k);
        }
      }

      for (final e in positionsBySource.entries) {
        final srcReg = registers[e.key]!;
        final width = min(e.value.length, bitsBySource[e.key]!.length);
        final captured = <int>{
          for (final k in e.value)
            if (k < dest.qBits.length) dest.qBits[k],
        };
        final context = CdcClassificationContext(
          module: module,
          registers: registers,
          driverOf: driverOf,
          combSources: combSources,
          destination: dest,
          source: srcReg,
          width: width,
          readersOf: readersOf,
          portBits: portBits,
          capturedBits: captured,
        );
        var kind = classifier.classify(context);
        final logic = logicBySource[e.key] ?? CdcCaptureLogic.none;
        final mixing = mixedBySource[e.key];
        // The logic in front of the capture decides before the chain behind
        // it does: a synchronizer cannot repair a glitch it captured. A
        // declared handshake keeps its answer; the declaration is about the
        // protocol, which the netlist cannot show.
        if (mixing != null && kind != CdcSyncKind.handshakeQualified) {
          kind = CdcSyncKind.mixedDomainLogic;
        } else if (logic != CdcCaptureLogic.none &&
            (kind == CdcSyncKind.twoFlop ||
                kind == CdcSyncKind.multiFlop ||
                kind == CdcSyncKind.grayCoded)) {
          kind = CdcSyncKind.logicBeforeSync;
        }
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
          syncKind: kind,
          captureLogic: logic,
          mixedClocks: kind == CdcSyncKind.mixedDomainLogic && mixing != null
              ? List<String>.unmodifiable(
                  <String>{
                    for (final key in mixing)
                      clockResolver.domainNameFor(key, netNames),
                  }.toList()..sort(),
                )
              : const <String>[],
          destName: _bitsName(captured, module, flopNames),
        );
        if (crossing.isSynchronized) {
          final stages = _syncStages(context, kind);
          chainStages.addAll(stages);
          crossing = crossing.copyWith(
            unmarkedStages: _unmarkedStages(
              stages,
              asyncRegBits,
              module,
              flopNames,
            ),
            intentDeclared:
                declaredIntent?.call(
                  sourceClock: crossing.sourceClock,
                  destClock: crossing.destClock,
                  netName: crossing.netName,
                ) ??
                false,
          );
        }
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
        found.add((crossing, context));
      }
    }

    crossings.sort((a, b) => a.destRegisterPath.compareTo(b.destRegisterPath));

    // Before the result is built: a walk a bound stopped adds a diagnostic.
    final reconvergences = _reconvergences(
      found,
      registers,
      readersOf,
      combOutputsOf,
      module,
      flopNames,
      diagnostics,
    );
    return CdcAnalysisResult(
      domains: domains,
      crossings: List.unmodifiable(crossings),
      diagnostics: List.unmodifiable(diagnostics),
      reconvergences: List.unmodifiable(reconvergences),
      asyncControls: asyncControls,
      heldPins: Map<String, int>.unmodifiable(held),
      moduleName: module.name,
      inputs: inputs,
      synchronizerFlops: _synchronizerFlops(
        registers,
        asyncRegBits,
        chainStages,
        module,
        flopNames,
      ),
    );
  }

  /// The Yosys cells whose every output is a combinational function of
  /// their inputs, all on `Y`. The walk back from an asynchronous pin goes
  /// through these and stops at anything else: a flop, a latch, a memory, a
  /// black box, a port.
  static const Set<String> combinationalCells = <String>{
    r'$not', r'$pos', r'$neg', r'$buf', r'$and', r'$or', r'$xor', //
    r'$xnor', r'$reduce_and', r'$reduce_or', r'$reduce_xor', r'$reduce_xnor',
    r'$reduce_bool', r'$logic_not', r'$logic_and', r'$logic_or', r'$mux',
    r'$pmux', r'$bmux', r'$bwmux', r'$demux', r'$eq', r'$ne', r'$eqx',
    r'$nex', r'$lt', r'$le', r'$gt', r'$ge', r'$add', r'$sub', r'$mul',
    r'$div', r'$mod', r'$divfloor', r'$modfloor', r'$pow', r'$shl', r'$shr',
    r'$sshl', r'$sshr', r'$shift', r'$shiftx', r'$lut', r'$sop', r'$_BUF_',
    r'$_NOT_', r'$_AND_', r'$_NAND_', r'$_OR_', r'$_NOR_', r'$_XOR_',
    r'$_XNOR_', r'$_ANDNOT_', r'$_ORNOT_', r'$_MUX_', r'$_NMUX_', r'$_AOI3_',
    r'$_OAI3_', r'$_AOI4_', r'$_OAI4_', r'$_MUX4_', r'$_MUX8_', r'$_MUX16_',
  };

  /// The asynchronous control pins of a register cell type: `ARST` of the
  /// `$adff` family, `SET` and `CLR` of the `$dffsr` family, `ALOAD` of the
  /// `$aldff` family. Empty for every other type.
  static List<String> asyncPinsOf(String cellType) {
    if (cellType.startsWith(r'$adff')) return const <String>['ARST'];
    if (cellType.startsWith(r'$dffsr')) return const <String>['SET', 'CLR'];
    if (cellType.startsWith(r'$aldff')) return const <String>['ALOAD'];
    return const <String>[];
  }

  /// How many net bits the walk back from one asynchronous pin visits
  /// before it stops. A reset is normally a few gates deep; the bound only
  /// stops a walk through a pathological cone, and a stopped walk still
  /// reports the pin (a cone that large is not an inverter).
  static const int _maxAsyncConeBits = AsyncConeEvaluator.defaultMaxBits;

  /// Every flop of [module] whose asynchronous control pin is driven by
  /// logic that can glitch, given the [heldBits] held at a constant.
  static List<CdcAsyncControlFromLogic> _asyncControlsFromLogic(
    Module module,
    Map<int, bool> heldBits,
    Map<int, String> netNames,
    Map<int, String> flopNames,
    List<String> diagnostics,
  ) {
    final cone = AsyncConeEvaluator(
      module,
      heldBits: heldBits,
      combinationalCells: combinationalCells,
    );
    final registerBits = <int>{
      for (final cell in module.cells.values)
        if (isRegister(cell.type)) ...bitsOf(cell.connections['Q']),
    };
    String? sourceName(int bit) => registerBits.contains(bit)
        ? _bitsName(<int>[bit], module, flopNames)
        : _bitsName(<int>[bit], module, netNames);

    final out = <CdcAsyncControlFromLogic>[];
    final names = module.cells.keys.toList()..sort();
    for (final name in names) {
      final cell = module.cells[name]!;
      final pins = asyncPinsOf(cell.type);
      for (final pin in pins) {
        final bits = cell.connections[pin] ?? const <BitRef>[];
        final glitching = <int>[];
        final leaves = <int>{};
        var truncated = false;
        for (final ref in bits) {
          final value = cone.evaluate(ref);
          if (!value.canGlitch) continue;
          if (ref is NetBit) glitching.add(ref.netId);
          leaves.addAll(value.leaves);
          truncated = truncated || value.truncated;
        }
        if (glitching.isEmpty) continue;
        if (truncated) {
          diagnostics.add(
            '$name: the logic on its asynchronous $pin pin is larger than '
            '$_maxAsyncConeBits net bits; the sources named are a part of '
            'them',
          );
        }
        final sources = <String?>{
          for (final b in leaves) sourceName(b),
        }.toList()..sort((a, b) => (a ?? '￿').compareTo(b ?? '￿'));
        out.add(
          CdcAsyncControlFromLogic(
            registerPath: name,
            pin: pin,
            role: _roleOf(cell, pin),
            netName: cone.declaredName(glitching.first, netNames),
            sources: List<String?>.unmodifiable(sources),
            sourcesTruncated: truncated,
            destName: _bitsName(
              bitsOf(cell.connections['Q']),
              module,
              flopNames,
            ),
            span: CdcSourceSpan.parse(cell.attributes['src']),
          ),
        );
      }
    }
    return List<CdcAsyncControlFromLogic>.unmodifiable(out);
  }

  /// What asserting [pin] of [cell] does: from the pin for a `$dffsr`, from
  /// the constant loaded for an `$aldff`, from the `ARST_VALUE` parameter
  /// for an `$adff`.
  static CdcAsyncPinRole _roleOf(Cell cell, String pin) {
    switch (pin) {
      case 'SET':
        return CdcAsyncPinRole.set;
      case 'CLR':
        return CdcAsyncPinRole.reset;
      case 'ALOAD':
        final loaded = cell.connections['AD'] ?? const <BitRef>[];
        if (loaded.isNotEmpty &&
            loaded.every(
              (b) => b == const ConstantBit(ConstantBitValue.zero),
            )) {
          return CdcAsyncPinRole.reset;
        }
        if (loaded.isNotEmpty &&
            loaded.every((b) => b == const ConstantBit(ConstantBitValue.one))) {
          return CdcAsyncPinRole.set;
        }
        return CdcAsyncPinRole.setOrReset;
      default:
        final value = cell.parameters['ARST_VALUE']?.trim();
        if (value == null || value.isEmpty) return CdcAsyncPinRole.setOrReset;
        if (RegExp(r'^0+$').hasMatch(value)) return CdcAsyncPinRole.reset;
        // The value is as wide as the flop: all ones sets every bit.
        if (RegExp(r'^1+$').hasMatch(value)) return CdcAsyncPinRole.set;
        return CdcAsyncPinRole.setOrReset;
    }
  }

  /// One note per asynchronous-input pattern that matches no input in
  /// [inputPorts] (the top-level inputs that are not clocks): a declaration
  /// that declares nothing must not look like one that worked.
  List<String> _unmatchedPatternNotes(
    Map<String, List<int>> inputPorts,
    String moduleName,
  ) {
    final notes = <String>[];
    for (final pattern in inputDeclarations.asynchronous) {
      if (inputPorts.keys.any(pattern.matches)) continue;
      notes.add(
        '${pattern.origin}: `${pattern.pattern}` matches no top-level input of '
        '$moduleName that is not a clock, so it declares nothing',
      );
    }
    return notes;
  }

  /// How each top-level input a flop samples is treated, sorted by name.
  ///
  /// In order: named by an asynchronous declaration
  /// ([CdcInputHandling.declared]); given a `set_input_delay -clock` by a
  /// constraint file ([CdcInputHandling.constraint], synchronous); sampled,
  /// through every one of its bits, only by flops that are the first stage
  /// of a synchronizer ([CdcInputHandling.inferred]: each flop's captured
  /// bits feed a next stage of its own domain directly and nothing else,
  /// [CdcClassificationContext.nextStage], and no flop samples the input on
  /// a reset or enable select); otherwise synchronous to the flops that
  /// sample it ([CdcInputHandling.assumed]). An input declared both ways is
  /// asynchronous, with a note. A constraint index counts toward its port
  /// by the port net's declared range (`Net.positionOf`).
  ///
  /// "Samples" is the crossing search's own reach: an input bit reaching a
  /// flop's data input, or the select of its own reset or enable
  /// multiplexer, directly or through one level of logic. An input that
  /// reaches only asynchronous reset pins is not sampled.
  List<CdcInputPort> _decideInputs({
    required Map<String, List<int>> inputPorts,
    required Module module,
    required Map<String, CdcRegister> registers,
    required Map<int, String> driverOf,
    required Map<int, Set<int>> combSources,
    required Map<String, List<List<int>>> controlInputs,
    required Map<int, Set<String>> readersOf,
    required Set<int> portBits,
    required List<String> diagnostics,
  }) {
    if (inputPorts.isEmpty) return const <CdcInputPort>[];
    final portOf = <int, String>{
      for (final MapEntry(key: name, value: bits) in inputPorts.entries)
        for (final bit in bits) bit: name,
    };
    // The input bits [bit] carries: itself, or the inputs of the one cell
    // that computes it.
    Iterable<int> inputBitsAt(int bit) => portOf.containsKey(bit)
        ? <int>[bit]
        : <int>[
            for (final b in combSources[bit] ?? const <int>{})
              if (portOf.containsKey(b)) b,
          ];

    final sampled = <String>{};
    // Port -> register -> the positions of its data input the port reaches.
    final dataReach = <String, Map<String, Set<int>>>{};
    // Ports a register samples on the select of its own reset or enable
    // multiplexer: that register is in use, never a synchronizer stage.
    final controlReach = <String>{};
    for (final r in registers.values) {
      final inputs = r.dataInputs;
      final controls = controlInputs[r.path];
      for (var k = 0; k < inputs.length; k++) {
        final data = inputs[k];
        if (data != null) {
          for (final bit in inputBitsAt(data)) {
            final port = portOf[bit]!;
            sampled.add(port);
            ((dataReach[port] ??= <String, Set<int>>{})[r.path] ??= <int>{})
                .add(k);
          }
        }
        if (controls == null) continue;
        for (final select in controls[k]) {
          for (final bit in inputBitsAt(select)) {
            sampled.add(portOf[bit]!);
            controlReach.add(portOf[bit]!);
          }
        }
      }
    }

    // Whether every flop that samples [port], through any of its bits, is
    // the first stage of a synchronizer. One sampler that is not (a flop in
    // use, an enable, a reset) means the port is used as a synchronous
    // signal somewhere, and a delay line beside that use (`x_d1 <= x;
    // x_d2 <= x_d1;`) is a pipeline, not a synchronizer: inferring the port
    // asynchronous would make that use a crossing on a correct
    // single-clock design. Such a port is decided by declaration only.
    bool onlySynchronizers(String port) {
      if (controlReach.contains(port)) return false;
      final reach = dataReach[port];
      if (reach == null || reach.isEmpty) return false;
      for (final MapEntry(key: path, value: positions) in reach.entries) {
        final dest = registers[path]!;
        final context = CdcClassificationContext(
          module: module,
          registers: registers,
          driverOf: driverOf,
          combSources: combSources,
          destination: dest,
          source: dest,
          width: 1,
          readersOf: readersOf,
          portBits: portBits,
          capturedBits: <int>{
            for (final k in positions)
              if (k < dest.qBits.length) dest.qBits[k],
          },
        );
        final step = context.nextStage(context.captureStage);
        if (step == null || step.combinational) return false;
      }
      return true;
    }

    final declarations = inputDeclarations;
    final out = <CdcInputPort>[];
    for (final port in sampled.toList()..sort()) {
      final declaredAsync = declarations.declaresAsynchronous(port);
      final declaredSync = declarations.declaresSynchronous(
        port,
        inputPorts[port]!.length,
        positionOf: module.nets[port]?.positionOf,
      );
      if (declaredAsync && declaredSync) {
        diagnostics.add(
          '`$port` is declared asynchronous and a constraint file gives it a '
          'set_input_delay; it is treated as asynchronous',
        );
      }
      out.add(
        CdcInputPort(
          port,
          declaredAsync
              ? CdcInputHandling.declared
              : declaredSync
              ? CdcInputHandling.constraint
              : onlySynchronizers(port)
              ? CdcInputHandling.inferred
              : CdcInputHandling.assumed,
        ),
      );
    }
    return List<CdcInputPort>.unmodifiable(out);
  }

  /// One [CdcSynchronizerFlop] per register with a bit in [asyncRegBits] or
  /// in one of [chainStages], in register path order.
  static List<CdcSynchronizerFlop> _synchronizerFlops(
    Map<String, CdcRegister> registers,
    Set<int> asyncRegBits,
    List<CdcSyncStage> chainStages,
    Module module,
    Map<int, String> flopNames,
  ) {
    final chainBits = <String, Set<int>>{};
    for (final stage in chainStages) {
      (chainBits[stage.register.path] ??= <int>{}).addAll(stage.bits);
    }
    final out = <CdcSynchronizerFlop>[];
    final paths = registers.keys.toList()..sort();
    for (final path in paths) {
      final r = registers[path]!;
      final marked = <int>{
        for (final b in r.qBits)
          if (asyncRegBits.contains(b)) b,
      };
      final inChain = chainBits[path] ?? const <int>{};
      if (marked.isEmpty && inChain.isEmpty) continue;
      final bits = <int>{...marked, ...inChain};
      out.add(
        CdcSynchronizerFlop(
          registerPath: path,
          bits: Set<int>.unmodifiable(bits),
          name: _bitsName(bits, module, flopNames) ?? path,
          span: r.span,
          asyncReg: bits.every(asyncRegBits.contains),
          inChain: inChain.isNotEmpty,
        ),
      );
    }
    return List<CdcSynchronizerFlop>.unmodifiable(out);
  }

  /// The most stages a synchronizer chain walk follows, the stage the
  /// crossing lands in included: the bound of the Pro classifier's own chain
  /// walk, so every stage it counts is walked here too.
  static const int _maxChainStages = 8;

  /// How many net bits the forward walk from one synchronizer's output
  /// visits before it stops. A synchronized signal normally reaches a few
  /// gates before the next flop; the bound only stops a walk through a
  /// pathological cone.
  static const int _maxReconvergenceBits = 4096;

  /// The stages of [context]'s synchronizer, in chain order, from the stage
  /// the crossing lands in: each next stage that is reached without logic,
  /// is not one already walked, at most [_maxChainStages] of them. Calls
  /// [truncated] when the bound, and nothing else, ended the walk.
  static List<CdcSyncStage> _chainStages(
    CdcClassificationContext context, {
    void Function()? truncated,
  }) {
    var stage = context.captureStage;
    final stages = <CdcSyncStage>[stage];
    final chain = <String>{stage.register.path};
    final seen = <int>{...stage.bits};
    CdcSyncStage? next() {
      final step = context.nextStage(stage, skip: chain);
      if (step == null || step.combinational) return null;
      if (step.stage.bits.any(seen.contains)) return null;
      return step.stage;
    }

    while (stages.length < _maxChainStages) {
      final following = next();
      if (following == null) return stages;
      seen.addAll(following.bits);
      chain.add(following.register.path);
      stages.add(following);
      stage = following;
    }
    if (truncated != null && next() != null) truncated();
    return stages;
  }

  /// The stages of [context]'s synchronizer: every stage the classifier
  /// counted. For a [CdcSyncKind.multiFlop] chain (Pro) that is every
  /// dedicated stage of the chain, walked as the classifier walks it. For a
  /// two-flop chain or a Gray pointer it is the stage the crossing lands in
  /// and the one after it, which are what the chain is recognized by; a
  /// further flop that reads only the second stage was not counted as a
  /// stage there.
  static List<CdcSyncStage> _syncStages(
    CdcClassificationContext context,
    CdcSyncKind kind,
  ) {
    if (kind == CdcSyncKind.multiFlop) return _chainStages(context);
    final next = context.nextStage(context.captureStage);
    return <CdcSyncStage>[
      context.captureStage,
      if (next != null && !next.combinational) next.stage,
    ];
  }

  /// The names of the [stages] of a synchronizer ([_syncStages]) that lack
  /// `ASYNC_REG`.
  static List<String> _unmarkedStages(
    List<CdcSyncStage> stages,
    Set<int> asyncRegBits,
    Module module,
    Map<int, String> netNames,
  ) {
    return List<String>.unmodifiable(<String>[
      for (final stage in stages)
        if (!stage.bits.every(asyncRegBits.contains))
          _bitsName(stage.bits, module, netNames) ?? stage.register.path,
    ]);
  }

  /// Where separately synchronized signals from one domain meet before a
  /// flop of the domain they were synchronized into.
  ///
  /// From the last stage of each synchronized crossing's chain, walks
  /// forward through combinational cells to the first flops of the
  /// destination domain that read the value, directly or through logic (a
  /// flop's own reset and enable multiplexers count as the flop). A flop
  /// reached by two or more signals synchronized from the same source domain
  /// into the same destination domain combines them. The bits of one
  /// Gray-coded source register count as one signal: they are synchronized
  /// bit by bit on purpose. One finding per set of signals, at the first
  /// combining flop by source position, with the others related. A walk
  /// that [_maxChainStages] or [_maxReconvergenceBits] stopped adds a note
  /// to [diagnostics] naming the synchronizer.
  static List<CdcReconvergence> _reconvergences(
    List<(CdcCrossing, CdcClassificationContext)> found,
    Map<String, CdcRegister> registers,
    Map<int, Set<String>> readersOf,
    Map<String, List<int>> combOutputsOf,
    Module module,
    Map<int, String> netNames,
    List<String> diagnostics,
  ) {
    final reachedBy = <String, Set<int>>{};
    // Said when a bound, not the design, ends a walk: a reconvergence beyond
    // it would be missed with nothing in the result. Once per synchronizer,
    // however many crossings land in it.
    void note(String message) {
      if (!diagnostics.contains(message)) diagnostics.add(message);
    }

    for (var i = 0; i < found.length; i++) {
      final (crossing, context) = found[i];
      if (!crossing.isSynchronized) continue;
      final synchronizer = crossing.destName ?? crossing.destRegisterPath;
      final stages = _chainStages(
        context,
        truncated: () => note(
          '$synchronizer: the synchronizer chain runs past '
          '$_maxChainStages stages; reconvergence beyond the last of them '
          'was not followed',
        ),
      );
      final chain = <String>{for (final s in stages) s.register.path};
      final stage = stages.last;
      final destKey = context.destination.domainKey;
      final queue = <int>[...stage.bits];
      final walked = <int>{...stage.bits};
      while (queue.isNotEmpty && walked.length <= _maxReconvergenceBits) {
        final bit = queue.removeLast();
        for (final reader in readersOf[bit] ?? const <String>{}) {
          final register = registers[reader];
          if (register != null) {
            if (register.domainKey == destKey && !chain.contains(reader)) {
              (reachedBy[reader] ??= <int>{}).add(i);
            }
            continue;
          }
          for (final out in combOutputsOf[reader] ?? const <int>[]) {
            if (walked.add(out)) queue.add(out);
          }
        }
      }
      if (queue.isNotEmpty) {
        note(
          '$synchronizer: the logic after this synchronizer reaches more '
          'than $_maxReconvergenceBits net bits; reconvergence beyond them '
          'was not followed',
        );
      }
    }

    // The set of signals each flop combines, per source and destination
    // domain; flops that combine the same set share one finding.
    final idsByKey = <String, List<int>>{};
    final flopsByKey = <String, List<String>>{};
    for (final MapEntry(key: flop, value: ids) in reachedBy.entries) {
      final byPair = <(Object, Object), Map<String, int>>{};
      for (final i in ids.toList()..sort()) {
        final (crossing, context) = found[i];
        final identity = crossing.syncKind == CdcSyncKind.grayCoded
            ? 'gray:${crossing.sourceRegisterPath}'
            : 'signal:$i';
        (byPair[(
                  context.source.domainKey,
                  context.destination.domainKey,
                )] ??=
                <String, int>{})
            .putIfAbsent(identity, () => i);
      }
      for (final signals in byPair.values) {
        if (signals.length < 2) continue;
        final ids = signals.values.toList()..sort();
        final key = ids.join(',');
        idsByKey[key] = ids;
        (flopsByKey[key] ??= <String>[]).add(flop);
      }
    }

    int byPosition(String a, String b) {
      final sa = registers[a]?.span;
      final sb = registers[b]?.span;
      final byFile = (sa?.file ?? '').compareTo(sb?.file ?? '');
      if (byFile != 0) return byFile;
      final byLine = (sa?.line ?? 0).compareTo(sb?.line ?? 0);
      return byLine != 0 ? byLine : a.compareTo(b);
    }

    final out = <CdcReconvergence>[];
    for (final MapEntry(:key, value: ids) in idsByKey.entries) {
      final flops = flopsByKey[key]!..sort(byPosition);
      final anchor = registers[flops.first]!;
      final crossings = <CdcCrossing>[for (final i in ids) found[i].$1];
      out.add(
        CdcReconvergence(
          destRegisterPath: anchor.path,
          destSpan: anchor.span,
          destName: _bitsName(anchor.qBits, module, netNames),
          sourceClock: crossings.first.sourceClock,
          destClock: crossings.first.destClock,
          signals: List<String>.unmodifiable(
            <String>{
              for (final c in crossings) c.netName ?? c.sourceRegisterPath,
            }.toList()..sort(),
          ),
          relatedSpans: List<CdcSourceSpan>.unmodifiable(<CdcSourceSpan>[
            for (final c in crossings)
              if (c.destSpan case final CdcSourceSpan s) s,
            for (final flop in flops.skip(1))
              if (registers[flop]?.span case final CdcSourceSpan s) s,
          ]),
          otherRegisterPaths: List<String>.unmodifiable(flops.skip(1)),
        ),
      );
    }
    out.sort((a, b) => byPosition(a.destRegisterPath, b.destRegisterPath));
    return out;
  }

  /// The name a reader would give [bits]: the name of the net carrying the
  /// first of them, with the positions of [bits] in that net when they are
  /// not all of it (`q[2]`, `q[3:0]`), counted from its least significant
  /// bit. `null` when the net has only a generated name.
  static String? _bitsName(
    Iterable<int> bits,
    Module module,
    Map<int, String> netNames,
  ) {
    final wanted = bits.toSet();
    if (wanted.isEmpty) return null;
    final name = netNames[wanted.first];
    if (name == null || name.startsWith(r'$')) return null;
    final netBits = module.nets[name]?.bits ?? module.ports[name]?.bits;
    if (netBits == null) return name;
    final positions = <int>[
      for (var i = 0; i < netBits.length; i++)
        if (netBits[i] case NetBit(:final netId) when wanted.contains(netId)) i,
    ];
    if (positions.isEmpty || positions.length == netBits.length) return name;
    final lo = positions.first;
    final hi = positions.last;
    if (hi - lo + 1 == positions.length) {
      return lo == hi ? '$name[$lo]' : '$name[$hi:$lo]';
    }
    return '$name[${positions.reversed.join(',')}]';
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

  /// Net bit id → the name a flop driving it is known by: the declared net
  /// rather than a port it also reaches (`r4`, not the output `q` that `r4`
  /// drives), a top-level name before a hierarchical alias, and a generated
  /// name only when there is nothing else.
  static Map<int, String> _flopNamesByBit(Module module) {
    final out = <int, String>{};
    final rankOf = <int, int>{};
    for (final entry in module.nets.entries) {
      final name = entry.key;
      final rank =
          _nameRank(name) * 2 + (module.ports.containsKey(name) ? 1 : 0);
      for (final bit in entry.value.bits) {
        if (bit is! NetBit) continue;
        final existing = rankOf[bit.netId];
        if (existing == null || rank < existing) {
          rankOf[bit.netId] = rank;
          out[bit.netId] = name;
        }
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
