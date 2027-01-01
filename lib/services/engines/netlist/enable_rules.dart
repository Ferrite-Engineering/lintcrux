// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/netlist/enable_netlist_reader.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:meta/meta.dart';

// The two rules of lintcrux#72 over the flattened netlist: a tick, strobe or
// clock enable comes from a flop.
//
// - `netlist/strobe-from-logic` finds the signals by name (a project list of
//   patterns, StrobeNamePatterns) and reports one whose bits are not all a
//   flip-flop's Q, a constant or an input.
// - `netlist/enable-from-logic` finds them by structure: a net that is the
//   enable of at least N flip-flop cells (N a project setting) and is driven
//   by logic. A counter tick, a compare of a counter with a constant (alone,
//   or ANDed with flops and inputs), is reported from two registers: a
//   register count cannot tell a tick from a state or write decode, which
//   often enables more registers than a tick does, but the register the
//   compare reads can (a counter steps itself; a state register is loaded
//   with constants).
//
// Both rest on one decision, what drives a bit (EnableDrivers.classify), and
// the structural rule on more: the threshold comparison
// (EnableFromLogicRule.meetsThreshold), the point-of-use exemption
// (EnableDrivers.isGateAtUse), the counter test (EnableDrivers.counterBits),
// the counter compare (EnableDrivers.isCounterCompare), the counter-tick
// test (EnableDrivers.isCounterTick) and the tick threshold
// (EnableFromLogicRule.counterTickThreshold). Each has a permanent mutation test
// (test/services/engines/netlist/enable_rules_mutation_test.dart).
//
// Logic at the point of use (`if (tick & run)`) is a net of its own for
// each always block, named by nobody, so the name rule never sees it. One
// block can still update many registers under it, so the structural rule
// passes an enable that is an AND of flops, constants and inputs (each may
// be inverted): the tick in it already comes from a flop. A compare anywhere
// in the AND (`if ((cnt == 9) & run)`) is still reported.

/// What drives a bit.
enum DriverKind {
  /// A flip-flop's Q.
  flop,

  /// A constant `0`, `1`, `x` or `z`.
  constant,

  /// An input port of the top module.
  input,

  /// A cell Yosys has no definition for (a vendor primitive declared as a
  /// black box): its pins are its own, and what is inside is unknown.
  blackBox,

  /// Nothing.
  undriven,

  /// Any other cell: a compare, a gate, a multiplexer, an adder, a latch.
  logic,
}

/// What a term of an enable is to the counter-tick test.
enum _TickTerm {
  /// A counter compare, or an AND with one and nothing but [gate] terms.
  tick,

  /// A flop, a constant, an input, an inverted one, or an AND of such.
  gate,

  /// Anything else: it makes the enable plain logic.
  other,
}

/// What drives one bit, after looking through `$pos` and `$buf`.
@immutable
class BitDriver {
  /// Creates the record.
  const BitDriver(this.kind, {this.cell, this.bit = ConstantBit.x});

  /// The kind of driver.
  final DriverKind kind;

  /// The index of the driving cell in [EnableNetlistScan.cells], for a
  /// [DriverKind.flop], [DriverKind.blackBox] or [DriverKind.logic].
  final int? cell;

  /// The bit the driver drives: the input bit after looking through wires.
  final int bit;
}

/// Who drives what in a scan.
abstract final class EnableDrivers {
  /// [bit] with every `$pos` and `$buf` in front of it looked through.
  static int root(EnableNetlistScan scan, int bit) {
    var b = bit;
    final seen = <int>{};
    while (!ConstantBit.isConstant(b) && seen.add(b)) {
      final next = scan.through[b];
      if (next == null) break;
      b = next;
    }
    return b;
  }

  /// The **driver classification**: what drives [bit] in [scan].
  static BitDriver classify(EnableNetlistScan scan, int bit) {
    final b = root(scan, bit);
    if (ConstantBit.isConstant(b)) {
      return BitDriver(DriverKind.constant, bit: b);
    }
    if (scan.inputs.contains(b)) return BitDriver(DriverKind.input, bit: b);
    final index = scan.driverOf[b];
    if (index == null) return BitDriver(DriverKind.undriven, bit: b);
    final cell = scan.cells[index];
    if (cell.isFlop) return BitDriver(DriverKind.flop, cell: index, bit: b);
    if (!cell.type.startsWith(r'$')) {
      return BitDriver(DriverKind.blackBox, cell: index, bit: b);
    }
    return BitDriver(DriverKind.logic, cell: index, bit: b);
  }

  /// The deepest AND tree [isGateAtUse] follows. Deeper than any qualifier
  /// list written by hand; a tree past it is reported, never passed.
  static const int maxGateDepth = 8;

  /// The **point-of-use exemption**: whether [bit], driven by logic, is
  /// logic at the point of use: an inverted flop, constant or input (`$not`,
  /// `$logic_not`), or an AND (`$and`, `$logic_and`) of one-bit terms each
  /// of which is a flop, a constant, an input, an inverted one or another
  /// such AND. `tick_q & run`, `tick_q && run && !stall` and `!busy_q` are;
  /// `(cnt == 9) & run`, `tick_q | run`, `!(a_q & b_q)` and an AND with a
  /// multi-bit operand are not.
  ///
  /// [classify] exists for the mutation proof only.
  static bool isGateAtUse(
    EnableNetlistScan scan,
    int bit, {
    @visibleForTesting
    BitDriver Function(EnableNetlistScan, int) classify =
        EnableDrivers.classify,
  }) {
    final d = classify(scan, bit);
    if (d.kind != DriverKind.logic) return false;
    return _gateTerm(scan, d, 0, classify);
  }

  static bool _isLeaf(DriverKind kind) =>
      kind == DriverKind.flop ||
      kind == DriverKind.constant ||
      kind == DriverKind.input;

  /// Whether the driver [d] is a leaf, an inverted leaf, or an AND of such
  /// terms [depth] levels down.
  static bool _gateTerm(
    EnableNetlistScan scan,
    BitDriver d,
    int depth,
    BitDriver Function(EnableNetlistScan, int) classify,
  ) {
    if (_isLeaf(d.kind)) return true;
    final index = d.cell;
    if (d.kind != DriverKind.logic || index == null) return false;
    final cell = scan.cells[index];
    final operands = cell.operands;
    if (operands.any((o) => o.length != 1)) return false;
    switch (cell.type) {
      case r'$not' || r'$logic_not' when operands.length == 1:
        return _isLeaf(classify(scan, operands.single.single).kind);
      case r'$and' || r'$logic_and' when operands.length == 2:
        if (depth >= maxGateDepth) return false;
        return operands.every(
          (o) => _gateTerm(scan, classify(scan, o.single), depth + 1, classify),
        );
      default:
        return false;
    }
  }

  /// The most cells the counter test walks back from one flip-flop's D
  /// through multiplexers before it gives up: a register whose adder is
  /// further away is not taken for a counter.
  static const int maxStepSearch = 64;

  /// The **counter test**: the Q bits of every counter register in [scan].
  ///
  /// A counter is a flip-flop whose next value is its own value plus or
  /// minus a constant: walking back from its D pin through multiplexers
  /// (a wrap, a load, a reset `opt_dff` left outside the flip-flop) reaches
  /// an `$add` of its own Q and a constant, or a `$sub` of a constant from
  /// its own Q. The adder's other bits may be constants (a narrower
  /// constant, zero-extended) or the Q of other flip-flops (a register
  /// Yosys split in two); at least one must be its own. A state register
  /// loaded with constants, and a register loaded with another register
  /// plus one, are not counters.
  ///
  /// [isStep] exists for the mutation proof only.
  static Set<int> counterBits(
    EnableNetlistScan scan, {
    @visibleForTesting
    bool Function(EnableNetlistScan, ScannedCell, Set<int>, Set<int>) isStep =
        EnableDrivers.isStepOf,
  }) {
    final flopQ = <int>{
      for (final cell in scan.cells)
        if (cell.isFlop)
          for (final b in cell.q)
            if (!ConstantBit.isConstant(b)) b,
    };
    final out = <int>{};
    for (final cell in scan.cells) {
      if (!cell.isFlop || cell.d.isEmpty) continue;
      final own = <int>{
        for (final b in cell.q)
          if (!ConstantBit.isConstant(b)) b,
      };
      if (own.isEmpty) continue;
      if (_stepsItself(scan, cell, own, flopQ, isStep)) out.addAll(own);
    }
    return out;
  }

  static bool _stepsItself(
    EnableNetlistScan scan,
    ScannedCell flop,
    Set<int> own,
    Set<int> flopQ,
    bool Function(EnableNetlistScan, ScannedCell, Set<int>, Set<int>) isStep,
  ) {
    final pending = <int>[...flop.d];
    final seen = <int>{};
    while (pending.isNotEmpty) {
      final b = root(scan, pending.removeLast());
      if (ConstantBit.isConstant(b)) continue;
      final index = scan.driverOf[b];
      if (index == null || !seen.add(index)) continue;
      if (seen.length > maxStepSearch) return false;
      final cell = scan.cells[index];
      if (EnableNetlistScan.muxTypes.contains(cell.type)) {
        cell.operands.forEach(pending.addAll);
      } else if (isStep(scan, cell, own, flopQ)) {
        return true;
      }
    }
    return false;
  }

  /// The **step test**: whether [cell] is the flip-flop whose Q bits are
  /// [own] plus or minus a constant: an `$add` with one operand constant,
  /// or a `$sub` of a constant, whose other operand is bits of [flopQ] (the
  /// Q bits of every flip-flop) and constants, at least one bit in [own].
  static bool isStepOf(
    EnableNetlistScan scan,
    ScannedCell cell,
    Set<int> own,
    Set<int> flopQ,
  ) {
    final ops = cell.operands;
    if (!EnableNetlistScan.stepTypes.contains(cell.type) || ops.length != 2) {
      return false;
    }
    if (_allConstant(scan, ops[1]) && _readsItself(scan, ops[0], own, flopQ)) {
      return true;
    }
    // A constant minus the register counts the other way round, but is not
    // the register stepping; an addition is the same either way round.
    return cell.type == r'$add' &&
        _allConstant(scan, ops[0]) &&
        _readsItself(scan, ops[1], own, flopQ);
  }

  static bool _allConstant(EnableNetlistScan scan, List<int> bits) =>
      bits.isNotEmpty &&
      bits.every((b) => ConstantBit.isConstant(root(scan, b)));

  /// Whether [bits] are flip-flop Qs and constants, at least one of them in
  /// [own].
  static bool _readsItself(
    EnableNetlistScan scan,
    List<int> bits,
    Set<int> own,
    Set<int> flopQ,
  ) {
    var itself = false;
    for (final bit in bits) {
      final b = root(scan, bit);
      if (ConstantBit.isConstant(b)) continue;
      if (!flopQ.contains(b)) return false;
      if (own.contains(b)) itself = true;
    }
    return itself;
  }

  /// The **counter compare**: whether the cell at [index] compares counter
  /// bits ([counters], from [counterBits]) with a constant: a compare
  /// (`$eq`, `$ne`, `$lt` and the rest) with one side a constant and the
  /// other counter bits and constants only, or a compare with zero or all
  /// ones (`$logic_not`, `$reduce_or`, `$reduce_bool`, `$reduce_and`) of
  /// counter bits. `cnt == 4'd9` and `!cnt` are; `cnt == limit` (a
  /// signal) and `state == S_LOAD` (not a counter) are not.
  static bool isCounterCompare(
    EnableNetlistScan scan,
    int index,
    Set<int> counters,
  ) {
    final cell = scan.cells[index];
    final ops = cell.operands;
    if (EnableNetlistScan.compareTypes.contains(cell.type) && ops.length == 2) {
      return (_allConstant(scan, ops[1]) &&
              _onlyCounter(scan, ops[0], counters)) ||
          (_allConstant(scan, ops[0]) && _onlyCounter(scan, ops[1], counters));
    }
    if (EnableNetlistScan.reduceTypes.contains(cell.type) && ops.length == 1) {
      return _onlyCounter(scan, ops.single, counters);
    }
    return false;
  }

  /// Whether [bits] are counter bits and constants, at least one a counter
  /// bit.
  static bool _onlyCounter(
    EnableNetlistScan scan,
    List<int> bits,
    Set<int> counters,
  ) {
    var any = false;
    for (final bit in bits) {
      final b = root(scan, bit);
      if (ConstantBit.isConstant(b)) continue;
      if (!counters.contains(b)) return false;
      any = true;
    }
    return any;
  }

  /// The **counter-tick test**: whether [bit], driven by logic, is a
  /// counter compare ([isCounterCompare]), or a one-bit AND (`$and`,
  /// `$logic_and`) with a counter compare among its terms and every other
  /// term a flop, a constant, an input, an inverted one, another counter
  /// compare or another such AND, up to [maxGateDepth] deep: a counter
  /// compare gated the way [isGateAtUse] allows. `cnt == 4'd9`,
  /// `run & (cnt == 4'd9)` and `(cnt == '0) & ~bclk_q` are;
  /// `(cnt == 4'd9) | run`, `(state == S_RUN) & (cnt == 4'd9)` (a state
  /// decode qualified by a count) and `state == S_LOAD` are not.
  ///
  /// [classify] and [compare] exist for the mutation proof only.
  static bool isCounterTick(
    EnableNetlistScan scan,
    int bit,
    Set<int> counters, {
    @visibleForTesting
    BitDriver Function(EnableNetlistScan, int) classify =
        EnableDrivers.classify,
    @visibleForTesting
    bool Function(EnableNetlistScan, int, Set<int>) compare =
        EnableDrivers.isCounterCompare,
  }) =>
      _tickTerm(scan, classify(scan, bit), 0, counters, classify, compare) ==
      _TickTerm.tick;

  static _TickTerm _tickTerm(
    EnableNetlistScan scan,
    BitDriver d,
    int depth,
    Set<int> counters,
    BitDriver Function(EnableNetlistScan, int) classify,
    bool Function(EnableNetlistScan, int, Set<int>) compare,
  ) {
    if (_isLeaf(d.kind)) return _TickTerm.gate;
    final index = d.cell;
    if (d.kind != DriverKind.logic || index == null) return _TickTerm.other;
    if (compare(scan, index, counters)) return _TickTerm.tick;
    final cell = scan.cells[index];
    final ops = cell.operands;
    if (ops.any((o) => o.length != 1)) return _TickTerm.other;
    switch (cell.type) {
      case r'$not' || r'$logic_not' when ops.length == 1:
        return _isLeaf(classify(scan, ops.single.single).kind)
            ? _TickTerm.gate
            : _TickTerm.other;
      case r'$and' || r'$logic_and' when ops.length == 2:
        if (depth >= maxGateDepth) return _TickTerm.other;
        var found = _TickTerm.gate;
        for (final o in ops) {
          final term = _tickTerm(
            scan,
            classify(scan, o.single),
            depth + 1,
            counters,
            classify,
            compare,
          );
          if (term == _TickTerm.other) return _TickTerm.other;
          if (term == _TickTerm.tick) found = _TickTerm.tick;
        }
        return found;
      default:
        return _TickTerm.other;
    }
  }

  /// For each enable bit (after [root]), the flip-flop cells it enables and
  /// the flip-flops they hold.
  static Map<int, ({int registers, int flipFlops})> enables(
    EnableNetlistScan scan,
  ) {
    final out = <int, ({int registers, int flipFlops})>{};
    for (final cell in scan.cells) {
      final en = cell.enable;
      if (en == null || !cell.isFlop) continue;
      final r = root(scan, en);
      final was = out[r];
      out[r] = (
        registers: (was?.registers ?? 0) + 1,
        flipFlops: (was?.flipFlops ?? 0) + cell.flipFlops,
      );
    }
    return out;
  }

  /// What a user reads for a cell type: `a compare`, `a multiplexer`.
  static String describe(String type) {
    const compares = <String>{
      r'$eq',
      r'$ne',
      r'$eqx',
      r'$nex',
      r'$lt',
      r'$le',
      r'$gt',
      r'$ge',
    };
    if (compares.contains(type)) return 'a compare';
    if (type == r'$mux' || type == r'$pmux' || type == r'$bmux') {
      return 'a multiplexer';
    }
    if (type.contains('latch') || type.contains('LATCH')) return 'a latch';
    if (type == r'$add' || type == r'$sub') return 'an adder';
    return 'logic';
  }
}

/// The signal-name patterns of `netlist/strobe-from-logic`.
///
/// Each pattern is matched against a signal's last name part (`tick` in
/// `u_uart.tick`), ignoring case:
///
/// - with a `*` or `?` it is a glob over the whole name: `strobe*` matches
///   `strobe` and `strobe_54`, `*_ce` matches `mul_ce`;
/// - without one it is a word, matched against the name's `_`-separated
///   parts: `tick` matches `tick`, `tick_1us`, `btn_tick` and `tick_bad`,
///   and `clk_en` matches `clk_en` and `core_clk_en`, but not `ticker`.
///
/// A name with a counting part, [counterParts], is never a strobe:
/// `tick_cnt`, `strobe_count` and `last_ticks` count ticks.
@immutable
class StrobeNamePatterns {
  /// The matcher for [patterns]. Blank entries are dropped.
  factory StrobeNamePatterns(List<String> patterns) {
    final kept = <String>[
      for (final p in patterns)
        if (p.trim().isNotEmpty) p.trim(),
    ];
    return StrobeNamePatterns._(
      List<String>.unmodifiable(kept),
      List.unmodifiable(<bool Function(String, List<String>)>[
        for (final p in kept) _matcherFor(p.toLowerCase()),
      ]),
    );
  }

  const StrobeNamePatterns._(this.patterns, this._matchers);

  /// The patterns as given.
  final List<String> patterns;

  final List<bool Function(String leaf, List<String> parts)> _matchers;

  /// The patterns a project starts with.
  static const List<String> defaults = <String>[
    'tick',
    '*_tick',
    'strobe*',
    '*_stb',
    '*_ce',
    'clk_en',
  ];

  /// Name parts that make a name a count, never a strobe.
  static const Set<String> counterParts = <String>{
    'cnt',
    'count',
    'counter',
    'ticks',
  };

  static bool Function(String, List<String>) _matcherFor(String pattern) {
    if (pattern.contains('*') || pattern.contains('?')) {
      final regex = RegExp(
        '^${pattern.split('').map((c) => switch (c) {
          '*' => '.*',
          '?' => '.',
          _ => RegExp.escape(c),
        }).join()}\$',
      );
      return (leaf, _) => regex.hasMatch(leaf);
    }
    final words = pattern.split('_');
    return (_, parts) {
      for (var i = 0; i + words.length <= parts.length; i++) {
        var all = true;
        for (var j = 0; j < words.length && all; j++) {
          all = parts[i + j] == words[j];
        }
        if (all) return true;
      }
      return false;
    };
  }

  /// [name]'s last part, without a trailing array index: `tick` for
  /// `gen[2].u_rx.tick`, `stb` for `lane.stb[3]`.
  static String leafOf(String name) {
    final dot = name.lastIndexOf('.');
    var leaf = dot < 0 ? name : name.substring(dot + 1);
    final bracket = leaf.indexOf('[');
    if (bracket > 0) leaf = leaf.substring(0, bracket);
    return leaf;
  }

  /// Whether [name] (a full flattened name) is a strobe by these patterns.
  bool matches(String name) {
    final leaf = leafOf(name).toLowerCase();
    final parts = leaf.split('_');
    if (parts.any(counterParts.contains)) return false;
    for (final m in _matchers) {
      if (m(leaf, parts)) return true;
    }
    return false;
  }
}

/// The project settings of the two enable rules, under
/// `perEngineOptions.netlist`.
abstract final class EnableRuleSettings {
  /// The patterns [options] gives under [NetlistRules.strobeNamesOption]
  /// (the defaults when absent), or the problem with what it gives: a value
  /// that is not a list of strings, or a list with no pattern in it. A
  /// problem is said, never read as "no names", which would turn the rule
  /// off without a word.
  static ({StrobeNamePatterns? patterns, String? problem}) strobeNames(
    Map<String, Object?> options,
  ) {
    const key = NetlistRules.strobeNamesOption;
    final raw = options[key];
    if (raw == null) {
      return (
        patterns: StrobeNamePatterns(StrobeNamePatterns.defaults),
        problem: null,
      );
    }
    if (raw is! List || raw.any((e) => e is! String)) {
      return (
        patterns: null,
        problem:
            'perEngineOptions.netlist.$key must be a list of signal-name '
            'patterns, such as ["tick", "*_stb"], but it is ${_shown(raw)}.',
      );
    }
    final patterns = StrobeNamePatterns(raw.cast<String>());
    if (patterns.patterns.isEmpty) {
      return (
        patterns: null,
        problem:
            'perEngineOptions.netlist.$key names no pattern, so no signal '
            'could be checked. Remove it to use the defaults '
            '(${StrobeNamePatterns.defaults.join(', ')}), or list the '
            'names your design uses.',
      );
    }
    return (patterns: patterns, problem: null);
  }

  /// The threshold [options] gives under [NetlistRules.enableFanOutOption]
  /// (the default when absent), or the problem with what it gives: anything
  /// but a whole number of 1 or more.
  static ({int? threshold, String? problem}) enableFanOut(
    Map<String, Object?> options,
  ) {
    const key = NetlistRules.enableFanOutOption;
    final raw = options[key];
    if (raw == null) {
      return (threshold: EnableFromLogicRule.defaultThreshold, problem: null);
    }
    if (raw is int && raw >= 1) return (threshold: raw, problem: null);
    return (
      threshold: null,
      problem:
          'perEngineOptions.netlist.$key must be a whole number of 1 or '
          'more, the registers a net must be the enable of to be reported, '
          'but it is ${_shown(raw)}.',
    );
  }

  static String _shown(Object? raw) => raw is String ? '"$raw"' : '$raw';
}

/// One finding of either enable rule.
@immutable
class EnableFinding {
  /// Creates the finding.
  const EnableFinding({
    required this.rule,
    required this.module,
    required this.driverType,
    required this.fanOut,
    required this.registers,
    required this.flipFlops,
    this.signal,
    this.net,
    this.span,
    this.declaration,
    this.instances = 1,
    this.counterTick = false,
  });

  /// `netlist/strobe-from-logic` or `netlist/enable-from-logic`.
  final NetlistRule rule;

  /// The top module.
  final String module;

  /// The signal's last name part (`tick_bad`), or `null` for a net the
  /// design never named.
  final String? signal;

  /// The signal's full flattened name (`u_rx.tick`), or `null` when unnamed.
  final String? net;

  /// The Yosys type of the cell that drives it (`$eq`).
  final String driverType;

  /// Where that cell is in the source, or `null` when Yosys recorded none.
  final CdcSourceSpan? span;

  /// Where the signal is declared, or `null`.
  final CdcSourceSpan? declaration;

  /// How many cell input pins read it.
  final int fanOut;

  /// How many flip-flop cells (registers) it is the enable of.
  final int registers;

  /// How many flip-flops those registers hold.
  final int flipFlops;

  /// How many instances of the same source line it stands for: after
  /// flattening each instance has its own copy.
  final int instances;

  /// For `netlist/enable-from-logic`, whether the enable is a counter tick
  /// ([EnableDrivers.isCounterTick]), reported from
  /// [EnableFromLogicRule.counterTickThreshold] registers.
  final bool counterTick;
}

/// `netlist/strobe-from-logic`: the name mode.
abstract final class StrobeFromLogicRule {
  /// The findings for [scan] under [patterns].
  ///
  /// One per driving cell: a signal and its aliases (a port of an instance
  /// connected to it) are one finding under the shortest name. The same
  /// source line in several instances is one finding that counts them.
  ///
  /// [classify] exists for the mutation proof only; every caller leaves it
  /// at its default.
  static List<EnableFinding> findings(
    EnableNetlistScan scan,
    StrobeNamePatterns patterns, {
    @visibleForTesting
    BitDriver Function(EnableNetlistScan, int) classify =
        EnableDrivers.classify,
  }) {
    final enables = EnableDrivers.enables(scan);
    // Driven bit -> its driver and the best-named signal on it. Keyed by
    // the driven bit (after looking through wires), which names one driver.
    final byDriver = <int, (BitDriver, ScannedNet)>{};
    for (final net in scan.nets) {
      if (!patterns.matches(net.name)) continue;
      BitDriver? logic;
      for (final bit in net.bits) {
        final d = classify(scan, bit);
        if (d.kind == DriverKind.logic) {
          logic = d;
          break;
        }
      }
      if (logic == null) continue;
      final held = byDriver[logic.bit];
      if (held == null || _better(net, held.$2, _spanOf(scan, logic.cell))) {
        byDriver[logic.bit] = (logic, net);
      }
    }
    final raw = <EnableFinding>[
      for (final (driver, net) in byDriver.values)
        _finding(
          NetlistRules.strobeFromLogic,
          scan,
          driver.cell,
          net,
          _fanOut(scan, net.bits),
          _enablesOf(scan, net.bits, enables),
        ),
    ];
    return _collapseInstances(raw);
  }
}

/// `netlist/enable-from-logic`: the structural mode.
abstract final class EnableFromLogicRule {
  /// The fan-out threshold a project starts with: a net driven by logic is
  /// reported when it is the enable of at least this many registers.
  ///
  /// Chosen on cv32e40p (OpenHW, flattened, Yosys 0.69 with yosys-slang),
  /// a CPU whose enables are pipeline stalls and handshakes,
  /// logic by design: of its 135 enables driven by logic, 5 reach two or
  /// more registers, 4 reach three, 2 reach four and none reaches five, so
  /// four reports the two widest shared enables and leaves the rest of a
  /// design like it quiet. Counting flip-flops instead of registers does not
  /// separate a shared enable from logic at the point of use: 62 of the 135
  /// reach 32 flip-flops, each a 32-bit register-file word behind its own
  /// write decode. A starting point, to tune on real designs.
  static const int defaultThreshold = 4;

  /// The **threshold comparison**: whether an enable of [registers]
  /// registers is reported under [threshold].
  static bool meetsThreshold(int registers, int threshold) =>
      registers >= threshold;

  /// The registers a counter tick ([EnableDrivers.isCounterTick]) is
  /// reported from. Chosen on two open designs (25 tops): their three
  /// counter ticks enable three and four registers, while the state-machine
  /// and register-write decodes a fan-out threshold alone cannot tell them
  /// from reach 28 and 64; a tick that paces a pair of registers is the
  /// issue's pattern as much as one that paces eight. On cv32e40p no enable
  /// is a counter tick. A single register behind a compare is left to the
  /// name rule, and to a project threshold of 1.
  static const int counterTickThreshold = 2;

  /// The findings for [scan] at [threshold].
  ///
  /// An enable that is logic at the point of use
  /// ([EnableDrivers.isGateAtUse]) is never reported, whatever its fan-out.
  /// Any other enable driven by logic is reported from [threshold]
  /// registers, and a counter tick ([EnableDrivers.isCounterTick]) also
  /// from [tickThreshold] ([counterTickThreshold]), whichever is lower.
  ///
  /// [classify], [meets], [gateAtUse], [tickThreshold], [counters] and
  /// [counterTick] exist for the mutation proof only; every caller leaves
  /// them at their defaults.
  static List<EnableFinding> findings(
    EnableNetlistScan scan,
    int threshold, {
    @visibleForTesting
    BitDriver Function(EnableNetlistScan, int) classify =
        EnableDrivers.classify,
    @visibleForTesting bool Function(int, int) meets = meetsThreshold,
    @visibleForTesting
    bool Function(EnableNetlistScan, int) gateAtUse = EnableDrivers.isGateAtUse,
    @visibleForTesting int tickThreshold = counterTickThreshold,
    @visibleForTesting
    Set<int> Function(EnableNetlistScan) counters = EnableDrivers.counterBits,
    @visibleForTesting
    bool Function(EnableNetlistScan, int, Set<int>) counterTick =
        EnableDrivers.isCounterTick,
  }) {
    final enables = EnableDrivers.enables(scan);
    Set<int>? counterSet; // computed once, when first needed
    // enable bit -> driving cell, and whether it is a counter tick
    final flagged = <int, ({int? cell, bool tick})>{};
    for (final MapEntry(key: bit, value: count) in enables.entries) {
      final atThreshold = meets(count.registers, threshold);
      if (!atThreshold && !meets(count.registers, tickThreshold)) continue;
      final d = classify(scan, bit);
      if (d.kind != DriverKind.logic) continue;
      if (gateAtUse(scan, bit)) continue;
      final tick = counterTick(scan, bit, counterSet ??= counters(scan));
      if (!atThreshold && !tick) continue;
      flagged[bit] = (cell: d.cell, tick: tick);
    }
    if (flagged.isEmpty) return const <EnableFinding>[];

    // The best name each flagged bit has, if any.
    final names = <int, ScannedNet>{};
    for (final net in scan.nets) {
      for (final b in net.bits) {
        if (ConstantBit.isConstant(b)) continue;
        final r = EnableDrivers.root(scan, b);
        if (!flagged.containsKey(r)) continue;
        final held = names[r];
        if (held == null ||
            _better(net, held, _spanOf(scan, flagged[r]!.cell))) {
          names[r] = net;
        }
      }
    }
    final raw = <EnableFinding>[
      for (final MapEntry(key: bit, value: hit) in flagged.entries)
        _finding(
          NetlistRules.enableFromLogic,
          scan,
          hit.cell,
          names[bit],
          _fanOut(scan, <int>[bit]),
          enables[bit]!,
          counterTick: hit.tick,
        ),
    ];
    return _collapseInstances(raw);
  }
}

/// Where the cell at [index] is in the source, if anywhere.
CdcSourceSpan? _spanOf(EnableNetlistScan scan, int? index) =>
    index == null ? null : CdcSourceSpan.parse(scan.cells[index].src);

EnableFinding _finding(
  NetlistRule rule,
  EnableNetlistScan scan,
  int? cellIndex,
  ScannedNet? net,
  int fanOut,
  ({int registers, int flipFlops}) enables, {
  bool counterTick = false,
}) {
  final cell = cellIndex == null ? null : scan.cells[cellIndex];
  final declaration = CdcSourceSpan.parse(net?.src);
  return EnableFinding(
    rule: rule,
    module: scan.module,
    signal: net == null ? null : StrobeNamePatterns.leafOf(net.name),
    net: net?.name,
    // A logic driver always has a cell; without one the type is unknown
    // rather than the finding dropped.
    driverType: cell?.type ?? '?',
    span: _spanOf(scan, cellIndex) ?? declaration,
    declaration: declaration,
    fanOut: fanOut,
    registers: enables.registers,
    flipFlops: enables.flipFlops,
    counterTick: counterTick,
  );
}

/// The cell input pins reading [bits] (each bit once).
int _fanOut(EnableNetlistScan scan, List<int> bits) {
  var total = 0;
  for (final b in bits.toSet()) {
    if (ConstantBit.isConstant(b)) continue;
    total += scan.loads[b] ?? 0;
  }
  return total;
}

({int registers, int flipFlops}) _enablesOf(
  EnableNetlistScan scan,
  List<int> bits,
  Map<int, ({int registers, int flipFlops})> enables,
) {
  var registers = 0;
  var flipFlops = 0;
  for (final b in <int>{
    for (final b in bits)
      if (!ConstantBit.isConstant(b)) EnableDrivers.root(scan, b),
  }) {
    final e = enables[b];
    if (e == null) continue;
    registers += e.registers;
    flipFlops += e.flipFlops;
  }
  return (registers: registers, flipFlops: flipFlops);
}

/// Whether [a] is the better of two names for one net driven by the cell at
/// [driver]. After flattening, a net driven inside an instance also carries
/// the names of the ports it reaches above (`u_rx.tick` and the parent's
/// `uart_tick`); the name to show is the one in the driver's own module,
/// which Yosys does not record. Taken as: declared in the driver's file at
/// or before its line, the nearest such first (a module declares a signal
/// above the logic that drives it); then declared in the driver's file;
/// then fewer hierarchy levels, shorter, first in order.
bool _better(ScannedNet a, ScannedNet b, CdcSourceSpan? driver) {
  final ra = _proximity(a, driver);
  final rb = _proximity(b, driver);
  if (ra != rb) return ra < rb;
  final da = '.'.allMatches(a.name).length;
  final db = '.'.allMatches(b.name).length;
  if (da != db) return da < db;
  if (a.name.length != b.name.length) return a.name.length < b.name.length;
  return a.name.compareTo(b.name) < 0;
}

/// Lower is nearer: the lines from [net]'s declaration down to [driver] in
/// the same file, else a large constant for the same file below the driver,
/// else a larger one.
int _proximity(ScannedNet net, CdcSourceSpan? driver) {
  const sameFileBelow = 1000000000;
  const elsewhere = 2000000000;
  final declared = CdcSourceSpan.parse(net.src);
  if (driver == null || declared == null || declared.file != driver.file) {
    return elsewhere;
  }
  final above = driver.line - declared.line;
  return above >= 0 ? above : sameFileBelow;
}

/// One finding per source line, signal name and driver: flattening gives
/// each instance its own copy of a block, and the fix is made once, in the
/// source. The kept finding has the largest fan-out of the group and counts
/// its instances.
List<EnableFinding> _collapseInstances(List<EnableFinding> findings) {
  final groups = <String, List<EnableFinding>>{};
  for (final f in findings) {
    final s = f.span;
    final key = [
      s?.file ?? '',
      s?.line ?? 0,
      s?.column ?? 0,
      f.signal ?? '',
      f.driverType,
    ].join('\u0000');
    (groups[key] ??= <EnableFinding>[]).add(f);
  }
  final out = <EnableFinding>[];
  for (final group in groups.values) {
    group.sort((a, b) {
      final byRegisters = b.registers.compareTo(a.registers);
      if (byRegisters != 0) return byRegisters;
      final byFanOut = b.fanOut.compareTo(a.fanOut);
      if (byFanOut != 0) return byFanOut;
      return (a.net ?? '').compareTo(b.net ?? '');
    });
    final kept = group.first;
    out.add(
      group.length == 1
          ? kept
          : EnableFinding(
              rule: kept.rule,
              module: kept.module,
              signal: kept.signal,
              net: kept.net,
              driverType: kept.driverType,
              span: kept.span,
              declaration: kept.declaration,
              fanOut: kept.fanOut,
              registers: kept.registers,
              flipFlops: kept.flipFlops,
              instances: group.length,
              counterTick: kept.counterTick,
            ),
    );
  }
  // Source order, so a run lists findings the same way every time.
  out.sort((a, b) {
    final fa = a.span?.file ?? '';
    final fb = b.span?.file ?? '';
    if (fa != fb) return fa.compareTo(fb);
    final la = a.span?.line ?? 0;
    final lb = b.span?.line ?? 0;
    if (la != lb) return la.compareTo(lb);
    final ca = a.span?.column ?? 0;
    final cb = b.span?.column ?? 0;
    if (ca != cb) return ca.compareTo(cb);
    return (a.signal ?? '').compareTo(b.signal ?? '');
  });
  return out;
}
