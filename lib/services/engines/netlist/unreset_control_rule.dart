// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/services/engines/netlist/flat_netlist_reader.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';

// The `netlist/unreset-control` rule (lintcrux#58), over the netlist Yosys
// writes after `proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean` (`opt_dff`
// turns a hold into an enable, so a flop's own enable is a port, not a mux
// loop).
//
// The rule, in three steps:
//
// 1. **Which flops have no reset** ([UnresetControlRule.classify]). `$dff`,
//    `$dffe`, `$aldff` and `$aldffe` have none. `$adff`, `$adffe`, `$dffsr`
//    and `$dffsre` have one. A `$sdff`, `$sdffe` or `$sdffce` (a synchronous
//    clear) has one only when a net named as a reset drives its `SRST`
//    ([UnresetControlRule.isResetName]); a clear driven by anything else is
//    logic, and the flop is X until the first clear. A declaration
//    initializer is not a reset: it never changes a flop's cell type.
// 2. **Reachability.** From each unreset flop's Q, forward through
//    combinational cells only (a `$` cell that is not a flop, a latch or a
//    memory), to a control input: a flop's `EN`, `SRST`, `ARST`, `SET` or
//    `CLR`, the `S` of a `$mux`, `$pmux` or `$bmux`, or a memory port's
//    enable. Propagation is per bit through the bitwise cells and the data
//    inputs of the multiplexers ([UnresetControlRule.affectedOutputs]), and
//    from any input bit to every output bit through the others. Cells whose
//    outputs nothing reads (a multiplexer `opt_dff` folded into an enable
//    and left behind) are left out.
// 3. **Qualification** (`_Evaluator`). A control input the
//    flop reaches is *masked* when constant propagation proves it does not
//    depend on the flop while every flop that has a reset holds its reset
//    value: each reset flop's Q is its reset value, the unreset flop's Q is
//    `tainted`, every other source (inputs, other unreset flops, memories)
//    is `unknown`, and the cells are evaluated in a four-valued domain
//    (0, 1, unknown, tainted) back from the control bit. The control is
//    masked exactly when it does not evaluate to `tainted`. The walk back is
//    bounded at [UnresetControlRule.qualifyDepth] cells; a source past the
//    bound, or met again on the walk (a combinational loop), is `tainted`,
//    so the bound can only leave a finding reported, never hide one.
//
// A flop is reported when at least one control input it reaches is not
// masked: one finding per register, naming the first such control input
// (fewest cells from the flop) and how many others there are.
//
// What the qualification proves is the state straight out of reset: the
// control input is decided without the unreset flop while the reset flops
// hold their reset values. It does not follow the design for later cycles.

/// The four values constant propagation works in.
enum TaintValue {
  /// A constant 0.
  zero,

  /// A constant 1.
  one,

  /// Not known, and independent of the unreset flop.
  unknown,

  /// Not known, and may depend on the unreset flop.
  tainted;

  /// Whether the value is a constant.
  bool get isConstant => this == zero || this == one;
}

/// Whether a flop has a reset, and the value it gives.
@immutable
class FlopResetClass {
  const FlopResetClass._(this.hasReset, this.resetValue);

  /// A flop with a reset; [value] is its reset value, least significant bit
  /// first, as [FlatNetlist] constants, or `null` when one value cannot be
  /// read from the cell (a `$dffsr`, set and cleared per bit).
  factory FlopResetClass.reset(List<int>? value) =>
      FlopResetClass._(true, value);

  /// A flop with no reset.
  static const FlopResetClass unreset = FlopResetClass._(false, null);

  /// Whether it has a reset.
  final bool hasReset;

  /// Its reset value; see [FlopResetClass.reset].
  final List<int>? resetValue;
}

/// A control input an unreset flop reaches.
@immutable
class UnresetControlHit {
  /// Creates the hit.
  const UnresetControlHit({
    required this.cell,
    required this.port,
    required this.index,
    required this.path,
    this.targetRegister,
  });

  /// The cell whose control input it is.
  final FlatCell cell;

  /// The port: `EN`, `SRST`, `ARST`, `SET`, `CLR`, `S`, `WR_EN`, `RD_EN`.
  final String port;

  /// The bit of [port] reached.
  final int index;

  /// The combinational cells from the flop's Q to [cell], in order.
  final List<FlatCell> path;

  /// For a flop's control input, the register that flop holds.
  final String? targetRegister;
}

/// One `netlist/unreset-control` finding: one register.
@immutable
class UnresetControlFinding {
  /// Creates the finding.
  const UnresetControlFinding({
    required this.module,
    required this.register,
    required this.flop,
    required this.control,
    required this.otherControls,
    required this.maskedControls,
    this.registerSrc,
    this.mergeKey,
  });

  /// The module (the flattened top).
  final String module;

  /// The register's name (`vld`, `u_rx.cnt`).
  final String register;

  /// The flop cell, whose `src` is the block that writes the register.
  final FlatCell flop;

  /// Where the register is declared.
  final String? registerSrc;

  /// The first control input it reaches that is not masked.
  final UnresetControlHit control;

  /// How many other unmasked control inputs (a cell's port, whatever its
  /// width) it reaches.
  final int otherControls;

  /// How many control inputs it reaches that reset flops mask on every bit
  /// it reaches.
  final int maskedControls;

  /// `unreset/reg:<module>.<register>` for a register of the top module.
  final String? mergeKey;
}

/// The `netlist/unreset-control` rule. See the comment at the top of this
/// file for the algorithm.
abstract final class UnresetControlRule {
  /// The merge-key topic: a register with no reset.
  static const String mergeTopic = 'unreset';

  /// How many combinational cells the qualification walks back from a
  /// control input before it takes the value as tainted.
  static const int qualifyDepth = 32;

  /// The flop cells and their control ports.
  static const Map<String, Set<String>> flopControlPorts =
      <String, Set<String>>{
        r'$dff': <String>{},
        r'$dffe': <String>{'EN'},
        r'$adff': <String>{'ARST'},
        r'$adffe': <String>{'ARST', 'EN'},
        r'$sdff': <String>{'SRST'},
        r'$sdffe': <String>{'SRST', 'EN'},
        r'$sdffce': <String>{'SRST', 'EN'},
        r'$dffsr': <String>{'SET', 'CLR'},
        r'$dffsre': <String>{'SET', 'CLR', 'EN'},
        r'$aldff': <String>{},
        r'$aldffe': <String>{'EN'},
      };

  /// The memory cells and the ports that are their enables.
  static const Map<String, Set<String>> memoryEnablePorts =
      <String, Set<String>>{
        r'$memrd': <String>{'EN'},
        r'$memrd_v2': <String>{'EN'},
        r'$memwr': <String>{'EN'},
        r'$memwr_v2': <String>{'EN'},
        r'$mem': <String>{'RD_EN', 'WR_EN'},
        r'$mem_v2': <String>{'RD_EN', 'WR_EN'},
      };

  /// Cells that hold state or are not logic: never walked through.
  static const Set<String> stateCells = <String>{
    r'$ff',
    r'$dlatch',
    r'$adlatch',
    r'$dlatchsr',
    r'$sr',
    r'$meminit',
    r'$meminit_v2',
    r'$memrd',
    r'$memrd_v2',
    r'$memwr',
    r'$memwr_v2',
    r'$mem',
    r'$mem_v2',
    r'$anyconst',
    r'$anyseq',
    r'$allconst',
    r'$allseq',
    r'$anyinit',
    r'$initstate',
  };

  /// The multiplexers whose `S` is a control input.
  static const Set<String> muxCells = <String>{r'$mux', r'$pmux', r'$bmux'};

  /// One word of a reset name: `rst`, `reset`, optionally with a one-letter
  /// or `sys`/`por` prefix and an `n`/`b` and `i`/`o` suffix (`rst_n`,
  /// `rstn`, `arst`, `srst`, `nreset`, `presetn`, `sysrst`, `rst_ni`). Words
  /// are split at every character that is not a letter, so `first` and
  /// `burst` are not reset names.
  static final RegExp _resetWord = RegExp(
    r'^(?:[nasphig]|sys|por)?(?:rst|reset)[nb]?[io]?$|^por$',
  );

  /// Whether [name] (a net name, possibly hierarchical) names a reset: one
  /// word of its last path element matches [_resetWord], case-insensitively.
  static bool isResetName(String name) {
    final last = name.split('.').last.toLowerCase();
    return last.split(RegExp('[^a-z]+')).any(_resetWord.hasMatch);
  }

  /// Whether [cell] is a flop this rule knows.
  static bool isFlop(FlatCell cell) => flopControlPorts.containsKey(cell.type);

  /// Whether [cell] is combinational logic: a `$` cell with an output that
  /// holds no state.
  static bool isCombinational(FlatCell cell) =>
      cell.type.startsWith(r'$') &&
      !isFlop(cell) &&
      !stateCells.contains(cell.type) &&
      cell.outputs.isNotEmpty;

  /// Whether [cell] has a reset, given [isResetBit], which says whether a
  /// bit is driven by a net named as a reset. `null` for a cell that is not
  /// a flop.
  static FlopResetClass? classify(
    FlatCell cell,
    bool Function(int bit) isResetBit,
  ) {
    switch (cell.type) {
      case r'$dff' || r'$dffe' || r'$aldff' || r'$aldffe':
        return FlopResetClass.unreset;
      case r'$adff' || r'$adffe':
        return FlopResetClass.reset(_constValue(cell, 'ARST_VALUE'));
      case r'$dffsr' || r'$dffsre':
        return FlopResetClass.reset(null);
      case r'$sdff' || r'$sdffe' || r'$sdffce':
        final srst = cell.connections['SRST'] ?? const <int>[];
        final named = srst.isNotEmpty && srst.every(isResetBit);
        return named
            ? FlopResetClass.reset(_constValue(cell, 'SRST_VALUE'))
            : FlopResetClass.unreset;
    }
    return null;
  }

  /// A constant parameter as bits, least significant first. A bit Yosys
  /// did not write (a value shorter than `WIDTH`) is `x`.
  static List<int> _constValue(FlatCell cell, String name) {
    final raw = cell.parameters[name] ?? '';
    final width = cell.intParameter('WIDTH', orElse: raw.length);
    return <int>[
      for (var i = 0; i < width; i++)
        if (i < raw.length)
          switch (raw[raw.length - 1 - i]) {
            '0' => FlatNetlist.bit0,
            '1' => FlatNetlist.bit1,
            _ => FlatNetlist.bitX,
          }
        else
          FlatNetlist.bitX,
    ];
  }

  /// The output bits of [cell] that input bit [index] of [port] can change.
  ///
  /// Per bit through the bitwise cells (`$not`, `$pos`, `$buf`, `$and`,
  /// `$or`, `$xor`, `$xnor`, with a signed operand's top bit reaching the
  /// bits it is extended into) and the data inputs of the multiplexers; from
  /// any input to every output through every other cell.
  static List<int> affectedOutputs(FlatCell cell, String port, int index) {
    final y = cell.connections['Y'];
    List<int> bitwise(String operand) {
      if (y == null) return _allOutputs(cell);
      final width = cell.intParameter('${operand}_WIDTH', orElse: y.length);
      return <int>[
        if (index < y.length) y[index],
        if (cell.flag('${operand}_SIGNED') && index == width - 1)
          for (var j = width; j < y.length; j++) y[j],
      ];
    }

    switch (cell.type) {
      case r'$not' || r'$pos' || r'$buf' when port == 'A':
        return bitwise('A');
      case r'$and' || r'$or' || r'$xor' || r'$xnor'
          when port == 'A' || port == 'B':
        return bitwise(port);
      case r'$mux' when y != null && (port == 'A' || port == 'B'):
        return <int>[if (index < y.length) y[index]];
      case r'$bwmux' when y != null:
        return <int>[if (index < y.length) y[index]];
      case r'$pmux' when y != null && y.isNotEmpty && port == 'A':
        return <int>[if (index < y.length) y[index]];
      case r'$pmux' || r'$bmux'
          when y != null && y.isNotEmpty && (port == 'A' || port == 'B'):
        return <int>[y[index % y.length]];
    }
    return _allOutputs(cell);
  }

  static List<int> _allOutputs(FlatCell cell) => <int>[
    for (final port in cell.outputs) ...?cell.connections[port],
  ];

  /// The findings for [netlist].
  ///
  /// [reach], [seed] and [useResetValues] exist for the mutation proof only
  /// (test/services/engines/netlist/unreset_control_mutation_test.dart);
  /// every caller leaves them at their defaults.
  static List<UnresetControlFinding> findings(
    FlatNetlist netlist, {
    @visibleForTesting
    List<int> Function(FlatCell cell, String port, int index) reach =
        affectedOutputs,
    @visibleForTesting TaintValue seed = TaintValue.tainted,
    @visibleForTesting bool useResetValues = true,
  }) => _Analysis(
    netlist,
    reach: reach,
    seed: seed,
    useResetValues: useResetValues,
  ).run();

  /// The merge key for [register] of [module], or `null` for a register
  /// inside an instance (its flattened name, `u_rx.cnt`, does not say which
  /// module declared it, so another engine names it differently) or a name
  /// that cannot form a key.
  static String? mergeKeyFor(String module, String register) {
    if (register.contains('.')) return null;
    final key = '$mergeTopic/reg:$module.$register';
    return MergeKey.isValid(key) ? key : null;
  }
}

typedef _PortBit = ({FlatCell cell, String port, int index});

class _Analysis {
  _Analysis(
    this.netlist, {
    required this.reach,
    required this.seed,
    required this.useResetValues,
  }) {
    for (final cell in netlist.cells) {
      cell.connections.forEach((port, bits) {
        final out = cell.outputs.contains(port);
        for (var i = 0; i < bits.length; i++) {
          final b = bits[i];
          if (b < 0) continue;
          final at = (cell: cell, port: port, index: i);
          if (out) {
            driver[b] = at;
          } else {
            (readers[b] ??= <_PortBit>[]).add(at);
          }
        }
      });
    }
    for (final net in netlist.nets) {
      if (net.hidden) continue;
      for (final b in net.bits) {
        if (b >= 0) (namesByBit[b] ??= <FlatNet>[]).add(net);
      }
    }
    for (final port in netlist.ports) {
      portNames.add(port.name);
    }
    _markLive();
    for (final cell in netlist.cells) {
      final cls = UnresetControlRule.classify(cell, _isResetBit);
      if (cls != null) flopClass[cell] = cls;
    }
  }

  final FlatNetlist netlist;
  final List<int> Function(FlatCell, String, int) reach;
  final TaintValue seed;
  final bool useResetValues;

  final Map<int, _PortBit> driver = <int, _PortBit>{};
  final Map<int, List<_PortBit>> readers = <int, List<_PortBit>>{};
  final Map<int, List<FlatNet>> namesByBit = <int, List<FlatNet>>{};
  final Set<String> portNames = <String>{};
  final Set<FlatCell> live = Set<FlatCell>.identity();
  final Map<FlatCell, FlopResetClass> flopClass =
      Map<FlatCell, FlopResetClass>.identity();
  final Map<FlatCell, String?> _registerNames =
      Map<FlatCell, String?>.identity();

  bool _isResetBit(int bit) =>
      bit >= 0 &&
      (namesByBit[bit] ?? const <FlatNet>[]).any(
        (n) => UnresetControlRule.isResetName(n.name),
      );

  /// Marks the combinational cells some output of which is read: by a flop,
  /// a memory, a black box, a cell with no output, a port of the module, or
  /// another live cell.
  void _markLive() {
    final queue = <int>[];
    final seen = <int>{};
    void need(int b) {
      if (b >= 0 && seen.add(b)) queue.add(b);
    }

    for (final port in netlist.ports) {
      if (port.direction != 'input') port.bits.forEach(need);
    }
    for (final cell in netlist.cells) {
      if (UnresetControlRule.isCombinational(cell)) continue;
      cell.connections.forEach((port, bits) {
        if (!cell.outputs.contains(port)) bits.forEach(need);
      });
    }
    while (queue.isNotEmpty) {
      final d = driver[queue.removeLast()];
      if (d == null || !UnresetControlRule.isCombinational(d.cell)) continue;
      if (!live.add(d.cell)) continue;
      d.cell.connections.forEach((port, bits) {
        if (!d.cell.outputs.contains(port)) bits.forEach(need);
      });
    }
  }

  /// The register [cell] holds: the name of a net that carries its Q,
  /// preferring a net that is not a port of the module, then the one that
  /// covers most of Q, then the shorter name. `null` when every net on Q is
  /// one Yosys named.
  String? registerOf(FlatCell cell) => _registerNames.putIfAbsent(cell, () {
    final q = cell.connections['Q'] ?? const <int>[];
    final overlap = <FlatNet, int>{};
    for (final b in q) {
      for (final net in namesByBit[b] ?? const <FlatNet>[]) {
        overlap[net] = (overlap[net] ?? 0) + 1;
      }
    }
    if (overlap.isEmpty) return null;
    final ranked = overlap.keys.toList()
      ..sort((a, b) {
        final pa = portNames.contains(a.name) ? 1 : 0;
        final pb = portNames.contains(b.name) ? 1 : 0;
        if (pa != pb) return pa - pb;
        final oa = overlap[a]!;
        final ob = overlap[b]!;
        if (oa != ob) return ob - oa;
        if (a.name.length != b.name.length) {
          return a.name.length - b.name.length;
        }
        return a.name.compareTo(b.name);
      });
    return ranked.first.name;
  });

  FlatNet? _registerNet(FlatCell cell, String name) {
    for (final b in cell.connections['Q'] ?? const <int>[]) {
      for (final net in namesByBit[b] ?? const <FlatNet>[]) {
        if (net.name == name) return net;
      }
    }
    return null;
  }

  /// Every control input [flop]'s Q reaches through combinational cells,
  /// fewest cells first.
  List<UnresetControlHit> hitsFrom(FlatCell flop) {
    final pred = <int, ({FlatCell cell, int from})?>{};
    final queue = <int>[];
    for (final b in flop.connections['Q'] ?? const <int>[]) {
      if (b >= 0 && !pred.containsKey(b)) {
        pred[b] = null;
        queue.add(b);
      }
    }
    final hits = <UnresetControlHit>[];
    final seenHits = <String>{};

    List<FlatCell> pathTo(int bit) {
      final cells = <FlatCell>[];
      var at = pred[bit];
      while (at != null) {
        cells.add(at.cell);
        at = pred[at.from];
      }
      return cells.reversed.toList(growable: false);
    }

    void hit(_PortBit at, int via) {
      if (!seenHits.add('${at.cell.name}\u0000${at.port}\u0000${at.index}')) {
        return;
      }
      hits.add(
        UnresetControlHit(
          cell: at.cell,
          port: at.port,
          index: at.index,
          path: pathTo(via),
          targetRegister: UnresetControlRule.isFlop(at.cell)
              ? registerOf(at.cell) ?? at.cell.name
              : null,
        ),
      );
    }

    for (var head = 0; head < queue.length; head++) {
      final b = queue[head];
      for (final at in readers[b] ?? const <_PortBit>[]) {
        final cell = at.cell;
        final flopPorts = UnresetControlRule.flopControlPorts[cell.type];
        if (flopPorts != null) {
          if (flopPorts.contains(at.port)) hit(at, b);
          continue;
        }
        final memPorts = UnresetControlRule.memoryEnablePorts[cell.type];
        if (memPorts != null) {
          if (memPorts.contains(at.port)) hit(at, b);
          continue;
        }
        if (!UnresetControlRule.isCombinational(cell) || !live.contains(cell)) {
          continue;
        }
        if (UnresetControlRule.muxCells.contains(cell.type) && at.port == 'S') {
          hit(at, b);
        }
        for (final out in reach(cell, at.port, at.index)) {
          if (out < 0 || pred.containsKey(out)) continue;
          pred[out] = (cell: cell, from: b);
          queue.add(out);
        }
      }
    }
    return hits;
  }

  List<UnresetControlFinding> run() {
    // Register name -> its unreset flop cells, in document order.
    final byRegister = <String, List<FlatCell>>{};
    for (final cell in netlist.cells) {
      final cls = flopClass[cell];
      if (cls == null || cls.hasReset) continue;
      final name = registerOf(cell) ?? cell.name;
      (byRegister[name] ??= <FlatCell>[]).add(cell);
    }

    final out = <UnresetControlFinding>[];
    for (final entry in byRegister.entries) {
      final unmasked = <(FlatCell, UnresetControlHit)>[];
      final masked = <UnresetControlHit>[];
      for (final flop in entry.value) {
        final hits = hitsFrom(flop);
        if (hits.isEmpty) continue;
        final eval = _Evaluator(
          this,
          flop,
          seed: seed,
          useResetValues: useResetValues,
        );
        for (final h in hits) {
          final bit = h.cell.connections[h.port]![h.index];
          if (eval.valueOf(bit) == TaintValue.tainted) {
            unmasked.add((flop, h));
          } else {
            masked.add(h);
          }
        }
      }
      if (unmasked.isEmpty) continue;
      // Fewest cells first; document order among equals (a stable sort).
      final ordered = List.of(unmasked);
      _stableSortBy(ordered, (e) => e.$2.path.length);
      final (flop, first) = ordered.first;
      final net = _registerNet(flop, entry.key);
      // Counted per control input (a cell's port), not per bit of it.
      String input(UnresetControlHit h) => '${h.cell.name}\u0000${h.port}';
      final unmaskedInputs = <String>{for (final (_, h) in unmasked) input(h)};
      final maskedInputs = <String>{
        for (final h in masked) input(h),
      }.difference(unmaskedInputs);
      out.add(
        UnresetControlFinding(
          module: netlist.module,
          register: entry.key,
          flop: flop,
          registerSrc: net?.src,
          control: first,
          otherControls: unmaskedInputs.length - 1,
          maskedControls: maskedInputs.length,
          mergeKey: net == null
              ? null
              : UnresetControlRule.mergeKeyFor(netlist.module, entry.key),
        ),
      );
    }
    return out;
  }

  static void _stableSortBy<T>(List<T> list, int Function(T) key) {
    final indexed =
        <(int, T)>[
          for (var i = 0; i < list.length; i++) (i, list[i]),
        ]..sort((a, b) {
          final c = key(a.$2).compareTo(key(b.$2));
          return c != 0 ? c : a.$1.compareTo(b.$1);
        });
    for (var i = 0; i < list.length; i++) {
      list[i] = indexed[i].$2;
    }
  }
}

/// Constant propagation for one unreset flop: the value of a bit while
/// every flop with a reset holds its reset value, with the flop's own Q
/// [TaintValue.tainted]. See the comment at the top of this file.
class _Evaluator {
  _Evaluator(
    this._analysis,
    this._flop, {
    required this.seed,
    required this.useResetValues,
  });

  final _Analysis _analysis;
  final FlatCell _flop;

  /// The value the flop's own Q takes.
  final TaintValue seed;

  /// Whether reset flops take their reset values (the mask).
  final bool useResetValues;

  final Map<int, TaintValue> _memo = <int, TaintValue>{};
  final Set<FlatCell> _onStack = Set<FlatCell>.identity();

  /// The value of [bit].
  TaintValue valueOf(int bit) => _bit(bit, 0);

  TaintValue _bit(int b, int depth) {
    if (b < 0) {
      return switch (b) {
        FlatNetlist.bit0 => TaintValue.zero,
        FlatNetlist.bit1 => TaintValue.one,
        _ => TaintValue.unknown,
      };
    }
    final known = _memo[b];
    if (known != null) return known;
    final d = _analysis.driver[b];
    if (d == null) return TaintValue.unknown;
    final cell = d.cell;
    if (identical(cell, _flop)) return seed;
    final cls = _analysis.flopClass[cell];
    if (cls != null) {
      final value = cls.resetValue;
      if (useResetValues && value != null && d.index < value.length) {
        return _bit(value[d.index], depth);
      }
      return TaintValue.unknown;
    }
    if (!UnresetControlRule.isCombinational(cell)) return TaintValue.unknown;
    if (depth >= UnresetControlRule.qualifyDepth || _onStack.contains(cell)) {
      return TaintValue.tainted;
    }
    _onStack.add(cell);
    final outputs = _evalCell(cell, depth + 1);
    _onStack.remove(cell);
    outputs.forEach((port, values) {
      final bits = cell.connections[port] ?? const <int>[];
      for (var i = 0; i < bits.length && i < values.length; i++) {
        if (bits[i] >= 0) _memo[bits[i]] = values[i];
      }
    });
    return _memo[b] ?? TaintValue.unknown;
  }

  List<TaintValue> _in(FlatCell cell, String port, int depth) => <TaintValue>[
    for (final b in cell.connections[port] ?? const <int>[]) _bit(b, depth),
  ];

  Map<String, List<TaintValue>> _evalCell(FlatCell cell, int depth) {
    final yWidth = cell.connections['Y']?.length ?? 0;
    List<TaintValue> operand(String port) => _ext(
      _in(cell, port, depth),
      yWidth,
      signed: cell.flag('${port}_SIGNED'),
    );
    List<TaintValue> single(TaintValue v) => <TaintValue>[
      v,
      for (var i = 1; i < yWidth; i++) TaintValue.zero,
    ];
    TaintValue bool_(String port) => _reduceOr(_in(cell, port, depth));

    final y = switch (cell.type) {
      r'$pos' || r'$buf' => operand('A'),
      r'$not' => <TaintValue>[for (final v in operand('A')) _not(v)],
      r'$and' => _zip(operand('A'), operand('B'), _and),
      r'$or' => _zip(operand('A'), operand('B'), _or),
      r'$xor' => _zip(operand('A'), operand('B'), _xor),
      r'$xnor' => _zip(operand('A'), operand('B'), (a, b) => _not(_xor(a, b))),
      r'$reduce_and' => single(_reduceAnd(_in(cell, 'A', depth))),
      r'$reduce_or' || r'$reduce_bool' => single(bool_('A')),
      r'$reduce_xor' => single(_reduceXor(_in(cell, 'A', depth))),
      r'$reduce_xnor' => single(_not(_reduceXor(_in(cell, 'A', depth)))),
      r'$logic_not' => single(_not(bool_('A'))),
      r'$logic_and' => single(_and(bool_('A'), bool_('B'))),
      r'$logic_or' => single(_or(bool_('A'), bool_('B'))),
      r'$eq' => single(_eq(cell, depth)),
      r'$ne' => single(_not(_eq(cell, depth))),
      r'$mux' => _zip3(
        _in(cell, 'A', depth),
        _in(cell, 'B', depth),
        _in(cell, 'S', depth).firstOrNull ?? TaintValue.unknown,
      ),
      r'$bwmux' => _bwmux(
        _in(cell, 'A', depth),
        _in(cell, 'B', depth),
        _in(cell, 'S', depth),
      ),
      r'$pmux' => _pmux(cell, depth),
      r'$bmux' => _bmux(cell, depth),
      _ => null,
    };
    if (y != null) return <String, List<TaintValue>>{'Y': y};

    // Any other cell: tainted wherever an input is tainted, else unknown,
    // on every output. Never a constant, so it can only add findings.
    var anyTaint = false;
    cell.connections.forEach((port, bits) {
      if (cell.outputs.contains(port)) return;
      for (final b in bits) {
        if (_bit(b, depth) == TaintValue.tainted) anyTaint = true;
      }
    });
    final v = anyTaint ? TaintValue.tainted : TaintValue.unknown;
    return <String, List<TaintValue>>{
      for (final port in cell.outputs)
        port: List<TaintValue>.filled(
          cell.connections[port]?.length ?? 0,
          v,
        ),
    };
  }

  TaintValue _eq(FlatCell cell, int depth) {
    final a = _in(cell, 'A', depth);
    final b = _in(cell, 'B', depth);
    final width = a.length > b.length ? a.length : b.length;
    final signed = cell.flag('A_SIGNED') && cell.flag('B_SIGNED');
    final ea = _ext(a, width, signed: signed);
    final eb = _ext(b, width, signed: signed);
    var allConst = true;
    var anyTaint = false;
    for (var i = 0; i < width; i++) {
      if (ea[i].isConstant && eb[i].isConstant) {
        if (ea[i] != eb[i]) return TaintValue.zero;
      } else {
        allConst = false;
      }
      if (ea[i] == TaintValue.tainted || eb[i] == TaintValue.tainted) {
        anyTaint = true;
      }
    }
    if (allConst) return TaintValue.one;
    return anyTaint ? TaintValue.tainted : TaintValue.unknown;
  }

  /// `$pmux`: with every select bit constant and at most one set, the
  /// input it selects; otherwise tainted when any input is, else unknown.
  List<TaintValue> _pmux(FlatCell cell, int depth) {
    final a = _in(cell, 'A', depth);
    final b = _in(cell, 'B', depth);
    final s = _in(cell, 'S', depth);
    final width = a.length;
    if (s.every((v) => v.isConstant)) {
      final hot = <int>[
        for (var k = 0; k < s.length; k++)
          if (s[k] == TaintValue.one) k,
      ];
      if (hot.isEmpty) return a;
      if (hot.length == 1 && b.length >= (hot.single + 1) * width) {
        return b.sublist(hot.single * width, (hot.single + 1) * width);
      }
    }
    return List<TaintValue>.filled(
      width,
      _coarse(<TaintValue>[...a, ...b, ...s]),
    );
  }

  /// `$bmux`: with the select constant, the slice it selects; otherwise
  /// tainted when any input is, else unknown.
  List<TaintValue> _bmux(FlatCell cell, int depth) {
    final a = _in(cell, 'A', depth);
    final s = _in(cell, 'S', depth);
    final width = cell.connections['Y']?.length ?? 0;
    if (s.every((v) => v.isConstant)) {
      var k = 0;
      for (var i = s.length - 1; i >= 0; i--) {
        k = (k << 1) | (s[i] == TaintValue.one ? 1 : 0);
      }
      if (a.length >= (k + 1) * width) {
        return a.sublist(k * width, (k + 1) * width);
      }
    }
    return List<TaintValue>.filled(width, _coarse(<TaintValue>[...a, ...s]));
  }

  static TaintValue _coarse(List<TaintValue> values) =>
      values.contains(TaintValue.tainted)
      ? TaintValue.tainted
      : TaintValue.unknown;

  static List<TaintValue> _ext(
    List<TaintValue> v,
    int width, {
    required bool signed,
  }) {
    if (v.length >= width) return v.sublist(0, width);
    final pad = signed && v.isNotEmpty ? v.last : TaintValue.zero;
    return <TaintValue>[...v, for (var i = v.length; i < width; i++) pad];
  }

  static List<TaintValue> _zip(
    List<TaintValue> a,
    List<TaintValue> b,
    TaintValue Function(TaintValue, TaintValue) op,
  ) => <TaintValue>[for (var i = 0; i < a.length; i++) op(a[i], b[i])];

  static List<TaintValue> _zip3(
    List<TaintValue> a,
    List<TaintValue> b,
    TaintValue s,
  ) => <TaintValue>[
    for (var i = 0; i < a.length; i++)
      _mux(a[i], i < b.length ? b[i] : TaintValue.unknown, s),
  ];

  static List<TaintValue> _bwmux(
    List<TaintValue> a,
    List<TaintValue> b,
    List<TaintValue> s,
  ) => <TaintValue>[
    for (var i = 0; i < a.length; i++)
      _mux(
        a[i],
        i < b.length ? b[i] : TaintValue.unknown,
        i < s.length ? s[i] : TaintValue.unknown,
      ),
  ];

  static TaintValue _not(TaintValue v) => switch (v) {
    TaintValue.zero => TaintValue.one,
    TaintValue.one => TaintValue.zero,
    _ => v,
  };

  static TaintValue _and(TaintValue a, TaintValue b) {
    if (a == TaintValue.zero || b == TaintValue.zero) return TaintValue.zero;
    if (a == TaintValue.one && b == TaintValue.one) return TaintValue.one;
    if (a == TaintValue.tainted || b == TaintValue.tainted) {
      return TaintValue.tainted;
    }
    return TaintValue.unknown;
  }

  static TaintValue _or(TaintValue a, TaintValue b) {
    if (a == TaintValue.one || b == TaintValue.one) return TaintValue.one;
    if (a == TaintValue.zero && b == TaintValue.zero) return TaintValue.zero;
    if (a == TaintValue.tainted || b == TaintValue.tainted) {
      return TaintValue.tainted;
    }
    return TaintValue.unknown;
  }

  static TaintValue _xor(TaintValue a, TaintValue b) {
    if (a.isConstant && b.isConstant) {
      return a == b ? TaintValue.zero : TaintValue.one;
    }
    if (a == TaintValue.tainted || b == TaintValue.tainted) {
      return TaintValue.tainted;
    }
    return TaintValue.unknown;
  }

  static TaintValue _mux(TaintValue a, TaintValue b, TaintValue s) {
    if (s == TaintValue.zero) return a;
    if (s == TaintValue.one) return b;
    if (a == b && a.isConstant) return a;
    if (s == TaintValue.tainted ||
        a == TaintValue.tainted ||
        b == TaintValue.tainted) {
      return TaintValue.tainted;
    }
    return TaintValue.unknown;
  }

  static TaintValue _reduceAnd(List<TaintValue> v) {
    var r = TaintValue.one;
    for (final x in v) {
      r = _and(r, x);
    }
    return r;
  }

  static TaintValue _reduceOr(List<TaintValue> v) {
    var r = TaintValue.zero;
    for (final x in v) {
      r = _or(r, x);
    }
    return r;
  }

  static TaintValue _reduceXor(List<TaintValue> v) {
    var r = TaintValue.zero;
    for (final x in v) {
      r = _xor(r, x);
    }
    return r;
  }
}
