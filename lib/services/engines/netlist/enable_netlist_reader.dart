// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show File;

import 'package:lintcrux/services/engines/yosys/yosys_json_pull_reader.dart';
import 'package:meta/meta.dart';

// What the `netlist/strobe-from-logic` and `netlist/enable-from-logic` rules
// (lintcrux#72) read from the flattened netlist: who drives each bit, which
// flip-flops have an enable and on which bit, how many cell inputs read each
// bit, and the design's named signals; for the counter-tick test, each
// flip-flop's D and Q and the inputs of the gates, compares, adders and
// multiplexers between them.
//
// The netlist is Yosys `write_json` after `proc; flatten; opt_clean;
// opt_dff; opt_clean` (NetlistStage.flattened). `opt_dff` folds the hold
// multiplexer of `if (en) q <= d;` into the flip-flop's EN pin (`$dffe`,
// `$sdffe`, `$adffe`, ...), so a flip-flop's enable is one bit on one pin.
// The `opt_clean` before it removes the wires proc leaves between the
// multiplexer and the flip-flop, without which `opt_dff` leaves the pair
// alone (seen with Yosys 0.69 and yosys-slang); the one after it removes the
// multiplexers `opt_dff` made dead, which would otherwise count as readers.
// Neither merges two equal expressions (that is `opt_merge`), so logic at
// the point of use, written once per consumer, stays one net per consumer.

/// A constant bit, as the scan stores it: Yosys writes a constant as the
/// string `"0"`, `"1"`, `"x"` or `"z"` where a net would be a number.
abstract final class ConstantBit {
  /// `"0"`.
  static const int zero = -1;

  /// `"1"`.
  static const int one = -2;

  /// `"x"`, and any other string.
  static const int x = -3;

  /// `"z"`.
  static const int z = -4;

  /// Whether [bit] is a constant rather than a net.
  static bool isConstant(int bit) => bit < 0;

  /// The scan's number for a bit as Yosys writes it.
  static int of(Object? raw) => switch (raw) {
    final int n when n >= 0 => n,
    '0' => zero,
    '1' => one,
    'z' => z,
    _ => x,
  };
}

/// One cell of the top module.
@immutable
class ScannedCell {
  /// Creates the record.
  const ScannedCell({
    required this.name,
    required this.type,
    this.src,
    this.flipFlops = 0,
    this.enable,
    this.operands = const <List<int>>[],
    this.d = const <int>[],
    this.q = const <int>[],
  });

  /// The cell's name.
  final String name;

  /// Its Yosys type: `$eq`, `$dffe`, or a module name for a black box.
  final String type;

  /// Its `src` attribute.
  final String? src;

  /// For a flip-flop cell, the flip-flops it holds (its Q width); 0 for
  /// anything else.
  final int flipFlops;

  /// For a flip-flop with an enable pin (`EN`, or `E` on a fine-grained
  /// cell), the bit on it; `null` otherwise.
  final int? enable;

  /// For a cell of [EnableNetlistScan.operandTypes], the bits on its `A` pin
  /// and, for a two-input cell, its `B` pin (for a multiplexer, its data
  /// inputs; the select is left out); empty for anything else.
  final List<List<int>> operands;

  /// For a flip-flop, the bits on its `D` pin; empty for anything else.
  final List<int> d;

  /// For a flip-flop, the bits on its `Q` pin; empty for anything else.
  final List<int> q;

  /// Whether the cell is a flip-flop.
  bool get isFlop => EnableNetlistScan.isFlopType(type);
}

/// One named signal of the top module.
@immutable
class ScannedNet {
  /// Creates the record.
  const ScannedNet({required this.name, required this.bits, this.src});

  /// Its name after flattening: `tick`, or `u_rx.tick` inside an instance.
  final String name;

  /// Its bits, least significant first (constants as [ConstantBit]s).
  final List<int> bits;

  /// Its `src` attribute: where it is declared.
  final String? src;
}

/// What [EnableNetlistReader] keeps of the top module of a flattened
/// netlist.
@immutable
class EnableNetlistScan {
  /// Creates the scan.
  const EnableNetlistScan({
    required this.module,
    required this.cells,
    required this.driverOf,
    required this.through,
    required this.inputs,
    required this.loads,
    required this.nets,
  });

  /// The top module's name.
  final String module;

  /// Every cell, in document order; [driverOf] indexes into it.
  final List<ScannedCell> cells;

  /// For each driven bit, the index in [cells] of the cell whose output it
  /// is.
  final Map<int, int> driverOf;

  /// For each output bit of a `$pos` or `$buf` cell, the bit on its input:
  /// a wire in all but name, which the rules look through.
  final Map<int, int> through;

  /// The bits of the top module's input ports.
  final Set<int> inputs;

  /// For each bit, how many cell input pins read it.
  final Map<int, int> loads;

  /// Every signal with a name the design gave (Yosys's own `$` names and
  /// `hide_name` wires are left out), in document order.
  final List<ScannedNet> nets;

  /// The coarse-grained flip-flop cell types.
  static const Set<String> coarseFlopTypes = <String>{
    r'$dff',
    r'$dffe',
    r'$adff',
    r'$adffe',
    r'$aldff',
    r'$aldffe',
    r'$sdff',
    r'$sdffe',
    r'$sdffce',
    r'$dffsr',
    r'$dffsre',
    r'$ff',
  };

  /// The gates whose inputs the scan keeps ([ScannedCell.operands]): the
  /// ones logic at the point of use is written with (`if (tick & run)`,
  /// `if (tick && !stall)`).
  static const Set<String> gateTypes = <String>{
    r'$and',
    r'$logic_and',
    r'$not',
    r'$logic_not',
  };

  /// The compares of a signal with another or with a constant.
  static const Set<String> compareTypes = <String>{
    r'$eq',
    r'$ne',
    r'$eqx',
    r'$nex',
    r'$lt',
    r'$le',
    r'$gt',
    r'$ge',
  };

  /// The one-operand cells that compare a signal with zero or all ones:
  /// `opt_expr` writes `cnt == 0` as `$logic_not`.
  static const Set<String> reduceTypes = <String>{
    r'$logic_not',
    r'$reduce_or',
    r'$reduce_bool',
    r'$reduce_and',
  };

  /// The adders a counter's next value comes from.
  static const Set<String> stepTypes = <String>{r'$add', r'$sub'};

  /// The multiplexers between a counter's adder and its flip-flop (a wrap,
  /// a load or a reset that `opt_dff` did not fold into the flip-flop).
  static const Set<String> muxTypes = <String>{r'$mux', r'$pmux'};

  /// The cells whose inputs the scan keeps ([ScannedCell.operands]): the
  /// union of [gateTypes], [compareTypes], [reduceTypes], [stepTypes] and
  /// [muxTypes] (a constant set cannot repeat `$logic_not`).
  static final Set<String> operandTypes = Set<String>.unmodifiable(<String>{
    ...gateTypes,
    ...compareTypes,
    ...reduceTypes,
    ...stepTypes,
    ...muxTypes,
  });

  /// Whether [type] is a flip-flop: a coarse-grained one, or a
  /// fine-grained `$_DFF*`, `$_SDFF*`, `$_ALDFF*` or `$_FF_`. A latch is
  /// not one.
  static bool isFlopType(String type) =>
      coarseFlopTypes.contains(type) ||
      type.startsWith(r'$_DFF') ||
      type.startsWith(r'$_SDFF') ||
      type.startsWith(r'$_ALDFF') ||
      type == r'$_FF_';
}

/// Reads what the enable rules need from a Yosys `write_json` document,
/// streaming: the top module's cells (type, `src`, outputs, a flip-flop's
/// width and enable bit), its input ports and its named signals. Every
/// other module, and every cell parameter, is skipped.
///
/// Malformed or truncated input throws [FormatException].
class EnableNetlistReader {
  /// Creates a reader. No state.
  const EnableNetlistReader();

  /// Reads [file]. [topModule] names the top; without it, the module whose
  /// `top` attribute is set.
  EnableNetlistScan readFile(File file, {String? topModule}) {
    final handle = file.openSync();
    try {
      return _Scanner(JsonPullReader(FileJsonChunks(handle))).read(topModule);
    } finally {
      handle.closeSync();
    }
  }

  /// Reads [json], a document already in memory.
  EnableNetlistScan readString(String json, {String? topModule}) =>
      _Scanner(JsonPullReader(StringJsonChunks(json))).read(topModule);
}

class _Module {
  _Module(this.name);

  final String name;
  bool top = false;
  final Set<int> inputs = <int>{};
  final List<ScannedCell> cells = <ScannedCell>[];
  final Map<int, int> driverOf = <int, int>{};
  final Map<int, int> through = <int, int>{};
  final Map<int, int> loads = <int, int>{};
  final List<ScannedNet> nets = <ScannedNet>[];

  EnableNetlistScan toScan() => EnableNetlistScan(
    module: name,
    cells: List<ScannedCell>.unmodifiable(cells),
    driverOf: Map<int, int>.unmodifiable(driverOf),
    through: Map<int, int>.unmodifiable(through),
    inputs: Set<int>.unmodifiable(inputs),
    loads: Map<int, int>.unmodifiable(loads),
    nets: List<ScannedNet>.unmodifiable(nets),
  );
}

class _Scanner {
  _Scanner(this._json);

  final JsonPullReader _json;

  EnableNetlistScan read(String? topModule) {
    _Module? chosen;
    _Module? marked;
    _json.readObject((key) {
      if (key != 'modules') {
        _json.skipValue();
        return;
      }
      _json.readObject((name) {
        // With a named top every other module is skipped unread; without
        // one each module is read and the one marked `top` kept.
        if (topModule != null && topModule.isNotEmpty && name != topModule) {
          _json.skipValue();
          return;
        }
        final _Module module;
        try {
          module = _readModule(name);
        } on FormatException catch (e) {
          throw FormatException('module "$name": ${e.message}');
        }
        if (topModule != null && topModule.isNotEmpty) {
          chosen = module;
        } else if (module.top) {
          marked ??= module;
        }
      });
    });
    _json.expectEnd();
    final top = chosen ?? marked;
    if (top == null) {
      throw FormatException(
        topModule != null && topModule.isNotEmpty
            ? 'the netlist has no module "$topModule"'
            : 'the netlist has no module marked top',
      );
    }
    return top.toScan();
  }

  _Module _readModule(String name) {
    final module = _Module(name);
    _json.readObject((key) {
      switch (key) {
        case 'attributes':
          _json.readObject((attr) {
            final value = _json.readScalarAsString();
            if (attr == 'top') module.top = _isSet(value);
          });
        case 'ports':
          _json.readObject((_) => _readPort(module));
        case 'cells':
          _json.readObject((cell) => _readCell(module, cell));
        case 'netnames':
          _json.readObject((net) => _readNet(module, net));
        default:
          _json.skipValue();
      }
    });
    return module;
  }

  void _readPort(_Module module) {
    String? direction;
    var bits = const <int>[];
    _json.readObject((field) {
      switch (field) {
        case 'direction':
          direction = _json.readString();
        case 'bits':
          bits = _readBits();
        default:
          _json.skipValue();
      }
    });
    if (direction == 'input') {
      for (final b in bits) {
        if (!ConstantBit.isConstant(b)) module.inputs.add(b);
      }
    }
  }

  void _readCell(_Module module, String cell) {
    String? type;
    String? src;
    final directions = <String, String>{};
    final connections = <String, List<int>>{};
    _json.readObject((field) {
      switch (field) {
        case 'type':
          type = _json.readString();
        case 'attributes':
          _json.readObject((attr) {
            if (attr == 'src') {
              src = _json.readScalarAsString();
            } else {
              _json.skipValue();
            }
          });
        case 'port_directions':
          _json.readObject((port) => directions[port] = _json.readString());
        case 'connections':
          _json.readObject((port) => connections[port] = _readBits());
        default:
          _json.skipValue();
      }
    });
    final t = type;
    if (t == null) throw FormatException('cell "$cell": `type` is missing');

    final index = module.cells.length;
    final isFlop = EnableNetlistScan.isFlopType(t);
    final enablePin = t.startsWith(r'$_') ? 'E' : 'EN';
    final enable = isFlop ? connections[enablePin] : null;
    final keepsOperands = EnableNetlistScan.operandTypes.contains(t);
    module.cells.add(
      ScannedCell(
        name: cell,
        type: t,
        src: src,
        flipFlops: isFlop ? (connections['Q']?.length ?? 0) : 0,
        enable: enable == null || enable.isEmpty ? null : enable.first,
        operands: keepsOperands
            ? List<List<int>>.unmodifiable(<List<int>>[
                for (final pin in const <String>['A', 'B'])
                  if (connections[pin] case final bits?)
                    List<int>.unmodifiable(bits),
              ])
            : const <List<int>>[],
        d: isFlop
            ? List<int>.unmodifiable(connections['D'] ?? const <int>[])
            : const <int>[],
        q: isFlop
            ? List<int>.unmodifiable(connections['Q'] ?? const <int>[])
            : const <int>[],
      ),
    );

    final isWire = t == r'$pos' || t == r'$buf';
    for (final MapEntry(key: port, value: bits) in connections.entries) {
      // A cell without port_directions (a black box Yosys has no
      // definition for) is read as all inputs: it then drives nothing, and
      // a bit only it drives counts as undriven, never as a flop.
      final direction = directions[port] ?? 'input';
      if (direction == 'output' || direction == 'inout') {
        final input = isWire ? connections['A'] : null;
        for (var i = 0; i < bits.length; i++) {
          final b = bits[i];
          if (ConstantBit.isConstant(b)) continue;
          module.driverOf[b] = index;
          if (isWire && port == 'Y') {
            module.through[b] = input != null && i < input.length
                ? input[i]
                : ConstantBit.zero;
          }
        }
      }
      if (direction == 'input' || direction == 'inout') {
        for (final b in bits) {
          if (ConstantBit.isConstant(b)) continue;
          module.loads[b] = (module.loads[b] ?? 0) + 1;
        }
      }
    }
  }

  void _readNet(_Module module, String net) {
    var hidden = false;
    var bits = const <int>[];
    String? src;
    _json.readObject((field) {
      switch (field) {
        case 'hide_name':
          final value = _json.readScalar();
          hidden = value is int && value != 0;
        case 'bits':
          bits = _readBits();
        case 'attributes':
          _json.readObject((attr) {
            if (attr == 'src') {
              src = _json.readScalarAsString();
            } else {
              _json.skipValue();
            }
          });
        default:
          _json.skipValue();
      }
    });
    if (hidden || net.startsWith(r'$')) return;
    module.nets.add(
      ScannedNet(name: net, bits: List<int>.unmodifiable(bits), src: src),
    );
  }

  List<int> _readBits() {
    final bits = <int>[];
    _json.readArray(() => bits.add(ConstantBit.of(_json.readScalar())));
    return bits;
  }

  /// Yosys writes the `top` attribute as a 32-character binary string, `1`
  /// in the last place, and as a plain `1` in older releases.
  static bool _isSet(String raw) {
    for (final code in raw.codeUnits) {
      if (code != 0x30) return true;
    }
    return false;
  }
}
