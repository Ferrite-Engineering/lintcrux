// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show File;

import 'package:lintcrux/services/engines/yosys/yosys_json_pull_reader.dart';
import 'package:meta/meta.dart';

/// The top module of a flattened Yosys netlist, as the netlist rules that
/// read `NetlistStage.flattened` see it.
///
/// A bit is a non-negative net id, or one of the constants [bit0], [bit1],
/// [bitX] and [bitZ].
@immutable
class FlatNetlist {
  /// Creates the model.
  const FlatNetlist({
    required this.module,
    required this.ports,
    required this.cells,
    required this.nets,
  });

  /// A constant `0` bit.
  static const int bit0 = -1;

  /// A constant `1` bit.
  static const int bit1 = -2;

  /// A constant `x` bit.
  static const int bitX = -3;

  /// A constant `z` bit.
  static const int bitZ = -4;

  /// The module's name.
  final String module;

  /// Its ports, in document order.
  final List<FlatPort> ports;

  /// Its cells, in document order.
  final List<FlatCell> cells;

  /// Its net names, in document order.
  final List<FlatNet> nets;
}

/// A port of [FlatNetlist.module].
@immutable
class FlatPort {
  /// Creates the port.
  const FlatPort({
    required this.name,
    required this.direction,
    required this.bits,
  });

  /// The port's name.
  final String name;

  /// `input`, `output` or `inout`.
  final String direction;

  /// Its bits, least significant first.
  final List<int> bits;
}

/// A cell of [FlatNetlist.module].
@immutable
class FlatCell {
  /// Creates the cell.
  const FlatCell({
    required this.name,
    required this.type,
    required this.parameters,
    required this.outputs,
    required this.connections,
    this.hidden = false,
    this.src,
  });

  /// The cell's name (`$auto$ff.cc:337:slice$12`, `u_rx.$procdff$4`).
  final String name;

  /// Its type: `$and`, `$dffe`, or a module name for a black box.
  final String type;

  /// Its parameters as Yosys writes them: a bit string, most significant
  /// first, for a constant (`00000000000000000000000000001000`), else text.
  final Map<String, String> parameters;

  /// The ports Yosys says are outputs (`port_directions`). Every other
  /// connected port is read as an input.
  final Set<String> outputs;

  /// Each port's bits, least significant first.
  final Map<String, List<int>> connections;

  /// Whether Yosys named the cell itself.
  final bool hidden;

  /// Its `src` attribute.
  final String? src;

  /// Parameter [name] as an integer, or [orElse] when it is missing or not a
  /// bit string.
  int intParameter(String name, {int orElse = 0}) {
    final raw = parameters[name];
    if (raw == null || raw.isEmpty) return orElse;
    var value = 0;
    for (final code in raw.codeUnits) {
      if (code == 0x30) {
        value <<= 1;
      } else if (code == 0x31) {
        value = (value << 1) | 1;
      } else {
        return orElse;
      }
    }
    return value;
  }

  /// Whether parameter [name] is a set flag (`A_SIGNED`, `CLK_ENABLE`).
  bool flag(String name) => intParameter(name) != 0;
}

/// A net name of [FlatNetlist.module].
@immutable
class FlatNet {
  /// Creates the net.
  const FlatNet({
    required this.name,
    required this.bits,
    this.hidden = false,
    this.src,
  });

  /// The name (`vld`, `u_rx.cnt`).
  final String name;

  /// Its bits, least significant first.
  final List<int> bits;

  /// Whether Yosys named it itself (`hide_name`, a `$` name).
  final bool hidden;

  /// Its `src` attribute: where it is declared.
  final String? src;
}

/// Reads the top module of a Yosys `write_json` document into a
/// [FlatNetlist], streaming: every other module is skipped unread, and of
/// each cell only its type, parameters, port directions, connections, name
/// flag and `src` are kept; of each net its bits, name flag and `src`.
///
/// Malformed or truncated input throws [FormatException]; so does a
/// document with no top module.
class FlatNetlistReader {
  /// Creates a reader. No state.
  const FlatNetlistReader();

  /// Reads [file]. [topModule] names the top; without it, the module whose
  /// `top` attribute is set.
  FlatNetlist readFile(File file, {String? topModule}) {
    final handle = file.openSync();
    try {
      return _FlatScanner(
        JsonPullReader(FileJsonChunks(handle)),
        topModule,
      ).read();
    } finally {
      handle.closeSync();
    }
  }

  /// Reads [json], a document already in memory.
  FlatNetlist readString(String json, {String? topModule}) =>
      _FlatScanner(JsonPullReader(StringJsonChunks(json)), topModule).read();
}

class _FlatScanner {
  _FlatScanner(this._json, this._topModule);

  final JsonPullReader _json;
  final String? _topModule;
  final Map<String, String> _interned = <String, String>{};

  FlatNetlist read() {
    FlatNetlist? found;
    _json.readObject((key) {
      if (key != 'modules') {
        _json.skipValue();
        return;
      }
      _json.readObject((name) {
        final named = _topModule;
        if (found != null || (named != null && name != named)) {
          _json.skipValue();
          return;
        }
        try {
          final module = _readModule(name, wanted: named != null);
          if (module != null) found = module;
        } on FormatException catch (e) {
          throw FormatException('module "$name": ${e.message}');
        }
      });
    });
    _json.expectEnd();
    final module = found;
    if (module == null) {
      throw FormatException(
        _topModule == null
            ? 'the netlist has no top module'
            : 'the netlist has no module "$_topModule"',
      );
    }
    return module;
  }

  /// Reads one module; returns it when it is [wanted] or marked `top`.
  /// Yosys writes `attributes` first, so a module that is not the top is
  /// skipped from there on.
  FlatNetlist? _readModule(String name, {required bool wanted}) {
    var keep = wanted ? true : null;
    final ports = <FlatPort>[];
    final cells = <FlatCell>[];
    final nets = <FlatNet>[];
    _json.readObject((key) {
      if (keep == false) {
        _json.skipValue();
        return;
      }
      switch (key) {
        case 'attributes':
          var top = false;
          _json.readObject((attr) {
            final value = _json.readScalarAsString();
            if (attr == 'top') top = _isSet(value);
          });
          keep ??= top;
        case 'ports':
          _json.readObject((port) => ports.add(_readPort(port)));
        case 'cells':
          _json.readObject((cell) => cells.add(_readCell(cell)));
        case 'netnames':
          _json.readObject((net) => nets.add(_readNet(net)));
        default:
          _json.skipValue();
      }
    });
    if (keep != true) return null;
    return FlatNetlist(
      module: name,
      ports: List<FlatPort>.unmodifiable(ports),
      cells: List<FlatCell>.unmodifiable(cells),
      nets: List<FlatNet>.unmodifiable(nets),
    );
  }

  FlatPort _readPort(String name) {
    String? direction;
    var bits = const <int>[];
    _json.readObject((key) {
      switch (key) {
        case 'direction':
          direction = _json.readString();
        case 'bits':
          bits = _readBits();
        default:
          _json.skipValue();
      }
    });
    final dir = direction;
    if (dir == null) {
      throw FormatException('port "$name": `direction` is missing');
    }
    return FlatPort(name: name, direction: dir, bits: bits);
  }

  FlatCell _readCell(String name) {
    String? type;
    var hidden = false;
    String? src;
    final parameters = <String, String>{};
    final outputs = <String>{};
    final connections = <String, List<int>>{};
    _json.readObject((key) {
      switch (key) {
        case 'type':
          type = _intern(_json.readString());
        case 'hide_name':
          hidden = _readHideName();
        case 'parameters':
          _json.readObject(
            (param) => parameters[_intern(param)] = _json.readScalarAsString(),
          );
        case 'attributes':
          _json.readObject((attr) {
            if (attr == 'src') {
              src = _json.readScalarAsString();
            } else {
              _json.skipValue();
            }
          });
        case 'port_directions':
          _json.readObject((port) {
            if (_json.readString() == 'output') outputs.add(_intern(port));
          });
        case 'connections':
          _json.readObject((port) => connections[_intern(port)] = _readBits());
        default:
          _json.skipValue();
      }
    });
    final cellType = type;
    if (cellType == null) {
      throw FormatException('cell "$name": `type` is missing');
    }
    return FlatCell(
      name: name,
      type: cellType,
      parameters: parameters,
      outputs: outputs,
      connections: connections,
      hidden: hidden || name.startsWith(r'$'),
      src: src,
    );
  }

  FlatNet _readNet(String name) {
    var hidden = false;
    var bits = const <int>[];
    String? src;
    _json.readObject((key) {
      switch (key) {
        case 'hide_name':
          hidden = _readHideName();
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
    return FlatNet(
      name: name,
      bits: bits,
      hidden: hidden || name.startsWith(r'$'),
      src: src,
    );
  }

  List<int> _readBits() {
    final bits = <int>[];
    _json.readArray(() {
      final value = _json.readScalar();
      bits.add(switch (value) {
        final int id when id >= 0 => id,
        '0' => FlatNetlist.bit0,
        '1' => FlatNetlist.bit1,
        'x' => FlatNetlist.bitX,
        'z' => FlatNetlist.bitZ,
        _ => throw FormatException('`$value` is not a netlist bit'),
      });
    });
    return List<int>.unmodifiable(bits);
  }

  bool _readHideName() {
    final value = _json.readScalar();
    if (value == null) return false;
    if (value is int) return value != 0;
    throw const FormatException('`hide_name` is not an integer');
  }

  String _intern(String value) => _interned.putIfAbsent(value, () => value);

  /// Yosys writes the `top` attribute as a 32-character binary string, `1`
  /// in the last place, and as a plain `1` in older releases.
  static bool _isSet(String raw) {
    for (final code in raw.codeUnits) {
      if (code != 0x30) return true;
    }
    return false;
  }
}
