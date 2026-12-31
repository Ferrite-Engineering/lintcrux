// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';
import 'package:meta/meta.dart';

/// What the logic driving one net bit is, seen from an asynchronous control
/// pin: [AsyncConeEvaluator.evaluate]'s answer.
@immutable
class AsyncConeValue {
  /// A constant bit: [value] is `true` or `false`, or `null` when the
  /// constant is unknown (`x`, `z`, or a cell this evaluator does not
  /// compute whose inputs are all constant).
  const AsyncConeValue.constant(this.value)
    : leaves = const <int>{},
      canGlitch = false,
      truncated = false;

  /// A bit that changes: [leaves] are the flop outputs, ports and other
  /// non-combinational net bits it is computed from.
  const AsyncConeValue.varying(
    this.leaves, {
    required this.canGlitch,
    this.truncated = false,
  }) : value = null;

  /// The constant's value when [isConstant]; `null` otherwise or unknown.
  final bool? value;

  /// The net bits at which the walk stopped: flop outputs, ports, outputs of
  /// cells that are not combinational, undriven bits. Empty for a constant.
  final Set<int> leaves;

  /// Whether some cell on the way combines two or more changing inputs, so
  /// the bit can glitch when two of them change together. An inverter, a
  /// buffer, and a gate whose other inputs are constants cannot.
  final bool canGlitch;

  /// Whether the walk stopped at its bound before it reached every leaf.
  final bool truncated;

  /// Whether the bit is a constant.
  bool get isConstant => leaves.isEmpty;

  @override
  String toString() => isConstant
      ? 'AsyncConeValue.constant($value)'
      : 'AsyncConeValue.varying($leaves, canGlitch: $canGlitch)';
}

/// One input of a gate the evaluator combines: its value, and the net bit it
/// came from (`null` for a value computed inside the cell, such as each side
/// of a `$logic_and`), so the same bit read twice counts once.
typedef _Input = ({int? bit, AsyncConeValue value});

/// Walks back from a net bit through combinational cells to the first flop,
/// port or other non-combinational bit, propagating constants, and says
/// whether the logic on the way can glitch.
///
/// The decision code of `cdc/async-reset-from-logic`. Its rule: a cell is
/// glitch-capable when two or more of the inputs its output depends on are
/// changing net bits (the same bit read twice is one input). A constant,
/// a held test pin included, is not changing, and a controlling constant (a
/// 0 into an AND, a 1 into an OR, a known select into a multiplexer) makes
/// the cell's output constant whatever the other inputs do. So an inverter,
/// a buffer, and a gate with one changing input are allowed, and
/// `a & ~a` (two changing inputs from one source) is not.
///
/// Its mutation proof is `test/services/engines/cdc/cdc_async_reset_test.dart`.
class AsyncConeEvaluator {
  /// Creates an evaluator over [module].
  ///
  /// [heldBits] are net bits held at a constant (a held test pin's bits).
  /// [combinationalCells] are the cell types walked through, each with its
  /// output on `Y`. A walk visits at most [maxBits] distinct net bits.
  ///
  /// [glitchThreshold] exists for the mutation proof; every caller leaves it
  /// at 2.
  AsyncConeEvaluator(
    this.module, {
    required Map<int, bool> heldBits,
    required Set<String> combinationalCells,
    this.maxBits = defaultMaxBits,
    @visibleForTesting this.glitchThreshold = 2,
  }) : _held = heldBits {
    for (final entry in module.cells.entries) {
      final cell = entry.value;
      if (!combinationalCells.contains(cell.type)) continue;
      final y = cell.connections['Y'] ?? const <BitRef>[];
      for (var i = 0; i < y.length; i++) {
        final bit = y[i];
        if (bit is! NetBit) continue;
        if (_driver.containsKey(bit.netId)) _multiDriven.add(bit.netId);
        _driver[bit.netId] = (cell, i);
      }
    }
  }

  /// The bound on the net bits one walk visits when none is given.
  static const int defaultMaxBits = 4096;

  /// The module walked.
  final Module module;

  /// The most distinct net bits one evaluator visits.
  final int maxBits;

  /// How many changing inputs make a cell glitch-capable: 2.
  final int glitchThreshold;

  final Map<int, bool> _held;
  final Map<int, (Cell, int)> _driver = <int, (Cell, int)>{};
  final Set<int> _multiDriven = <int>{};
  final Map<int, AsyncConeValue> _memo = <int, AsyncConeValue>{};
  final Set<int> _inProgress = <int>{};

  /// The most cells deep one walk goes.
  static const int _maxDepth = 256;

  /// Net bits computed by the current walk (memoized ones are free).
  int _visits = 0;

  /// What drives [ref]. Each call from outside starts a walk of its own,
  /// bounded by [maxBits]; what earlier walks computed is reused.
  AsyncConeValue evaluate(BitRef ref) {
    if (_inProgress.isEmpty) _visits = 0;
    switch (ref) {
      case ConstantBit(:final value):
        return AsyncConeValue.constant(switch (value) {
          ConstantBitValue.zero => false,
          ConstantBitValue.one => true,
          ConstantBitValue.x || ConstantBitValue.z => null,
        });
      case NetBit(:final netId):
        return _bit(netId);
    }
  }

  /// The name of the net carrying [bit], or of the first net back through
  /// inverters and buffers that has a declared name: the net a reader
  /// wrote on the pin (`clr1_n`), when Yosys put an inverter of its own
  /// between it and the pin. When there is none, a declared net one inverter
  /// or buffer after [bit]: `proc` folds the inverter of
  /// `assign clr1_n = ~(fa & fb)` into the reset's polarity and wires the
  /// pin to the AND, so `clr1_n` is the inverter's output. `null` when
  /// none has a declared name.
  String? declaredName(int bit, Map<int, String> netNames) {
    bool declared(String? name) => name != null && !name.startsWith(r'$');
    var current = bit;
    for (var step = 0; step < 8; step++) {
      final name = netNames[current];
      if (declared(name)) return name;
      final driver = _driver[current];
      if (driver == null) break;
      final (cell, i) = driver;
      final next = _singleInput(cell, i);
      if (next is! NetBit) break;
      current = next.netId;
    }
    var readers = _inverterOutputsByInput;
    if (readers == null) {
      readers = <int, List<int>>{};
      for (final MapEntry(key: out, value: (cell, i)) in _driver.entries) {
        if (_singleInput(cell, i) case NetBit(:final netId)) {
          (readers[netId] ??= <int>[]).add(out);
        }
      }
      _inverterOutputsByInput = readers;
    }
    for (final out in readers[bit] ?? const <int>[]) {
      if (declared(netNames[out])) return netNames[out];
    }
    return null;
  }

  /// Inverter and buffer outputs by the bit they read, built on first use.
  Map<int, List<int>>? _inverterOutputsByInput;

  /// The one input bit output [i] of [cell] passes or inverts, when [cell]
  /// is an inverter or a buffer; `null` otherwise.
  static BitRef? _singleInput(Cell cell, int i) => switch (cell.type) {
    r'$not' || r'$pos' || r'$buf' || r'$_NOT_' || r'$_BUF_' =>
      cell.connections['A']?.length == cell.connections['Y']?.length
          ? _at(cell.connections['A'], i)
          : null,
    r'$logic_not' =>
      (cell.connections['A']?.length == 1 && i == 0)
          ? cell.connections['A']!.single
          : null,
    _ => null,
  };

  AsyncConeValue _bit(int bit) {
    final held = _held[bit];
    if (held != null) return AsyncConeValue.constant(held);
    final known = _memo[bit];
    if (known != null) return known;
    final driver = _driver[bit];
    if (driver == null) {
      return AsyncConeValue.varying(<int>{bit}, canGlitch: false);
    }
    // A bit driven twice, or reached again on its own path (a
    // combinational loop), is never an inverter: report it as logic.
    if (_multiDriven.contains(bit) || _inProgress.contains(bit)) {
      return AsyncConeValue.varying(<int>{bit}, canGlitch: true);
    }
    // The depth bound keeps the recursion far from the stack's limit on a
    // worker isolate; a reset 256 gates deep is not an inverter either.
    if (++_visits > maxBits || _inProgress.length >= _maxDepth) {
      return AsyncConeValue.varying(
        <int>{bit},
        canGlitch: true,
        truncated: true,
      );
    }
    _inProgress.add(bit);
    final (cell, i) = driver;
    final value = _cellBit(cell, i);
    _inProgress.remove(bit);
    _memo[bit] = value;
    return value;
  }

  static BitRef? _at(List<BitRef>? bits, int i) =>
      bits != null && i < bits.length ? bits[i] : null;

  _Input _in(BitRef ref) =>
      (bit: ref is NetBit ? ref.netId : null, value: evaluate(ref));

  List<_Input> _ins(List<BitRef>? refs) => <_Input>[
    if (refs != null)
      for (final r in refs) _in(r),
  ];

  /// Output bit [i] of [cell].
  AsyncConeValue _cellBit(Cell cell, int i) {
    final c = cell.connections;
    final width = c['Y']?.length ?? 0;
    bool bitwise(String port) => c[port]?.length == width;
    switch (cell.type) {
      case r'$not' || r'$_NOT_' when bitwise('A'):
        return _invert(evaluate(c['A']![i]));
      case r'$pos' || r'$buf' || r'$_BUF_' when bitwise('A'):
        return evaluate(c['A']![i]);
      case r'$and' || r'$_AND_' when bitwise('A') && bitwise('B'):
        return _and(<_Input>[_in(c['A']![i]), _in(c['B']![i])]);
      case r'$_NAND_':
        return _invert(_and(<_Input>[..._ins(c['A']), ..._ins(c['B'])]));
      case r'$or' || r'$_OR_' when bitwise('A') && bitwise('B'):
        return _or(<_Input>[_in(c['A']![i]), _in(c['B']![i])]);
      case r'$_NOR_':
        return _invert(_or(<_Input>[..._ins(c['A']), ..._ins(c['B'])]));
      case r'$reduce_and':
        return i == 0
            ? _and(_ins(c['A']))
            : const AsyncConeValue.constant(false);
      case r'$reduce_or' || r'$reduce_bool':
        return i == 0
            ? _or(_ins(c['A']))
            : const AsyncConeValue.constant(false);
      case r'$logic_not':
        return i == 0
            ? _invert(_or(_ins(c['A'])))
            : const AsyncConeValue.constant(false);
      case r'$logic_and':
        return i == 0
            ? _and(<_Input>[
                (bit: null, value: _or(_ins(c['A']))),
                (bit: null, value: _or(_ins(c['B']))),
              ])
            : const AsyncConeValue.constant(false);
      case r'$logic_or':
        return i == 0
            ? _or(<_Input>[
                (bit: null, value: _or(_ins(c['A']))),
                (bit: null, value: _or(_ins(c['B']))),
              ])
            : const AsyncConeValue.constant(false);
      case r'$mux' || r'$_MUX_' when bitwise('A') && bitwise('B'):
        final s = c['S'] ?? const <BitRef>[];
        if (s.length == 1) {
          final select = evaluate(s.single);
          // Y = S ? B : A.
          if (select.isConstant && select.value != null) {
            return evaluate(select.value! ? c['B']![i] : c['A']![i]);
          }
          return _combine(<_Input>[
            _in(c['A']![i]),
            _in(c['B']![i]),
            if (!select.isConstant) _in(s.single),
          ]);
        }
    }
    // Any other combinational cell: every output bit depends on every
    // input bit.
    return _combine(<_Input>[
      for (final e in c.entries)
        if (e.key != 'Y') ..._ins(e.value),
    ]);
  }

  static AsyncConeValue _invert(AsyncConeValue v) => v.isConstant
      ? AsyncConeValue.constant(v.value == null ? null : !v.value!)
      : v;

  /// AND: a constant 0 decides it; constant 1s drop out.
  AsyncConeValue _and(List<_Input> ins) => _gate(ins, controlling: false);

  /// OR: a constant 1 decides it; constant 0s drop out.
  AsyncConeValue _or(List<_Input> ins) => _gate(ins, controlling: true);

  AsyncConeValue _gate(List<_Input> ins, {required bool controlling}) {
    var unknown = false;
    for (final input in ins) {
      final v = input.value;
      if (!v.isConstant) continue;
      if (v.value == controlling) return AsyncConeValue.constant(controlling);
      if (v.value == null) unknown = true;
    }
    final changing = <_Input>[
      for (final input in ins)
        if (!input.value.isConstant) input,
    ];
    if (changing.isEmpty) {
      return AsyncConeValue.constant(unknown ? null : !controlling);
    }
    return _combine(changing);
  }

  /// A cell whose output depends on all of [ins], none of them controlling.
  AsyncConeValue _combine(List<_Input> ins) {
    final changing = <_Input>[
      for (final input in ins)
        if (!input.value.isConstant) input,
    ];
    if (changing.isEmpty) {
      // Every input constant: a constant, of a value only the gates above
      // compute.
      return const AsyncConeValue.constant(null);
    }
    final distinct = <Object>{
      for (final (index, input) in changing.indexed)
        input.bit ?? ('computed', index),
    };
    final leaves = <int>{for (final input in changing) ...input.value.leaves};
    return AsyncConeValue.varying(
      leaves,
      canGlitch:
          distinct.length >= glitchThreshold ||
          changing.any((input) => input.value.canGlitch),
      truncated: changing.any((input) => input.value.truncated),
    );
  }
}
