// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show File;

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/services/engines/yosys/yosys_json_pull_reader.dart';

/// Reads the part of a Yosys `write_json` document the CDC analysis uses,
/// without holding the document, or a decoded copy of it, in memory.
///
/// A flattened SoC netlist is large: OpenTitan's earlgrey writes 864 MB.
/// Decoding that with `jsonDecode` first builds a generic map-and-list tree
/// several times the size of the text, and only then the [NetlistModel], so
/// the run ran out of memory long before the analysis started. This reader
/// walks the bytes once, a chunk at a time, and builds the model directly.
///
/// What it keeps, which is what the analysis and its resolvers and
/// classifiers read:
///
/// * one module: the one named `topModule`, or with no name the first module
///   whose `top` attribute is set (the module `NetlistModel.topModule`
///   returns). Every other module is skipped unread. With a name that is not
///   in the document, the model has no module, as `modules[topModule]` would
///   be `null` in a fully decoded one;
/// * that module's attributes, its ports (direction and bits) and its net
///   names (bits, `hide_name` and an `ASYNC_REG` attribute);
/// * each cell's type, `hide_name`, connections, `src` attribute and
///   `ARST_VALUE` parameter;
/// * for a `$scopeinfo` cell ([scopeInfoType]) also its `module` and
///   `hdlname` attributes and its `TYPE` parameter: which module each
///   flattened instance path is an instance of.
///
/// What it drops: every other cell parameter, port directions, every other cell
/// attribute, and every other net attribute. An attribute value that is an object or a
/// list reads as an empty string. Everything kept has exactly the value
/// [YosysJsonParser] would give it.
///
/// Malformed or truncated input throws [FormatException].
class CdcNetlistReader {
  /// Creates a reader. No state; instances are interchangeable.
  ///
  /// [keepNetSource] also keeps each net's `src` attribute, where the RTL
  /// declares it: what the netlist engine's rules locate a port or a flop's
  /// declaration by. The CDC analysis does not read it.
  const CdcNetlistReader({this.keepNetSource = false});

  /// Whether each net's `src` attribute is kept as well as `ASYNC_REG`.
  final bool keepNetSource;

  /// The cell type `flatten` leaves where an instance was: its `module`
  /// attribute names the module the instance path is an instance of.
  static const String scopeInfoType = r'$scopeinfo';

  /// Reads the netlist in [file].
  NetlistModel readFile(File file, {String? topModule}) {
    final handle = file.openSync();
    try {
      return _NetlistBuilder(
        JsonPullReader(FileJsonChunks(handle)),
        topModule,
        keepNetSource: keepNetSource,
      ).read();
    } finally {
      handle.closeSync();
    }
  }

  /// Reads the netlist in [json], a document already in memory.
  ///
  /// Used when Yosys's output reached the engine as a string; the string is
  /// encoded a slice at a time, so no second full-size copy is made.
  NetlistModel readString(String json, {String? topModule}) => _NetlistBuilder(
    JsonPullReader(StringJsonChunks(json)),
    topModule,
    keepNetSource: keepNetSource,
  ).read();
}

/// Builds the [NetlistModel] from the token stream.
class _NetlistBuilder {
  _NetlistBuilder(this._json, this._topModule, {required this.keepNetSource});

  final JsonPullReader _json;
  final String? _topModule;
  final bool keepNetSource;

  /// One [NetBit] per net id, shared by every reference to that id.
  final List<NetBit?> _netBits = <NetBit?>[];

  /// Canonical copies of the short strings that repeat on every cell: cell
  /// types and connection port names.
  final Map<String, String> _interned = <String, String>{};

  NetlistModel read() {
    var creator = '';
    final modules = <String, Module>{};
    _json.readObject((key) {
      switch (key) {
        case 'creator':
          creator = _json.readScalarAsString();
        case 'modules':
          _json.readObject((name) {
            final module = _readModule(name, keepTop: modules.isEmpty);
            if (module != null) modules[name] = module;
          });
        default:
          _json.skipValue();
      }
    });
    _json.expectEnd();
    return NetlistModel(creator: creator, modules: modules);
  }

  /// Reads one module, returning it when it is the one to keep.
  ///
  /// [keepTop] is false once a top-marked module has been kept: with no
  /// name to look for, the first one wins.
  Module? _readModule(String name, {required bool keepTop}) {
    final named = _topModule;
    if (named != null && name != named) {
      _json.skipValue();
      return null;
    }
    if (named == null && !keepTop) {
      _json.skipValue();
      return null;
    }
    // Known to be wanted when it is the named module; otherwise decided by
    // its `top` attribute, which Yosys writes first.
    var wanted = named != null ? true : null;
    var attributes = <String, String>{};
    final ports = <String, Port>{};
    final cells = <String, Cell>{};
    final nets = <String, Net>{};
    _json.readObject((key) {
      if (wanted == false) {
        _json.skipValue();
        return;
      }
      try {
        switch (key) {
          case 'attributes':
            attributes = _readAttributes();
            wanted ??= _isSet(attributes['top']);
          case 'ports':
            _json.readObject((port) => ports[port] = _readPort(port));
          case 'cells':
            _json.readObject((cell) => cells[cell] = _readCell(cell));
          case 'netnames':
            _json.readObject((net) => nets[net] = _readNet(net));
          default:
            _json.skipValue();
        }
      } on FormatException catch (e) {
        throw FormatException('module "$name": ${e.message}');
      }
    });
    if (wanted == false) return null;
    if (wanted == null && !_isSet(attributes['top'])) return null;
    return Module(
      name: name,
      attributes: attributes,
      ports: ports,
      cells: cells,
      nets: nets,
    );
  }

  Port _readPort(String name) {
    String? direction;
    var bits = const <BitRef>[];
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
    return Port(name: name, direction: PortDirection.fromJson(dir), bits: bits);
  }

  Cell _readCell(String name) {
    String? type;
    var hideName = false;
    var attributes = const <String, String>{};
    var parameters = const <String, String>{};
    var connections = const <String, List<BitRef>>{};
    // Yosys writes `type` before `parameters` and `attributes`; a document
    // that does not is read keeping the scope fields until the type is
    // known, and they are dropped below when it is not a `$scopeinfo`.
    bool scope() => type == null || type == CdcNetlistReader.scopeInfoType;
    _json.readObject((key) {
      switch (key) {
        case 'type':
          type = _intern(_json.readString());
        case 'hide_name':
          hideName = _readHideName();
        case 'parameters':
          parameters = _readArstValueOnly(keepType: scope());
        case 'attributes':
          attributes = _readSrcOnly(keepScope: scope());
        case 'connections':
          final read = <String, List<BitRef>>{};
          _json.readObject((port) => read[_intern(port)] = _readBits());
          connections = read;
        default:
          _json.skipValue();
      }
    });
    final cellType = type;
    if (cellType == null) {
      throw FormatException('cell "$name": `type` is missing');
    }
    if (cellType != CdcNetlistReader.scopeInfoType) {
      if (parameters.containsKey('TYPE')) {
        parameters = <String, String>{
          for (final e in parameters.entries)
            if (e.key != 'TYPE') e.key: e.value,
        };
      }
      if (attributes.containsKey('module') ||
          attributes.containsKey('hdlname')) {
        attributes = <String, String>{
          for (final e in attributes.entries)
            if (e.key == 'src') e.key: e.value,
        };
      }
    }
    return Cell(
      name: name,
      type: cellType,
      parameters: parameters,
      attributes: attributes,
      portDirections: const <String, PortDirection>{},
      connections: connections,
      hideName: hideName,
    );
  }

  Net _readNet(String name) {
    var hideName = false;
    var bits = const <BitRef>[];
    var attributes = const <String, String>{};
    var offset = 0;
    var upto = false;
    _json.readObject((key) {
      switch (key) {
        case 'hide_name':
          hideName = _readHideName();
        case 'bits':
          bits = _readBits();
        case 'attributes':
          attributes = _readAsyncRegOnly();
        // The declared range, which says which bit a constraint's `din[3]`
        // names (`Net.positionOf`).
        case 'offset':
          offset = switch (_json.readScalar()) {
            null => 0,
            final int value => value,
            _ => throw const FormatException('`offset` is not an integer'),
          };
        case 'upto':
          upto = switch (_json.readScalar()) {
            null => false,
            final int value => value != 0,
            final bool value => value,
            _ => throw const FormatException('`upto` is not an integer'),
          };
        default:
          _json.skipValue();
      }
    });
    return Net(
      name: name,
      bits: bits,
      attributes: attributes,
      hideName: hideName,
      offset: offset,
      upto: upto,
    );
  }

  /// A net's attributes, keeping `ASYNC_REG` (in any case) only: the one
  /// the analysis reads, to tell a marked synchronizer stage. Yosys keeps it
  /// on the net the RTL declared rather than on the flop. With
  /// [keepNetSource], `src` too.
  Map<String, String> _readAsyncRegOnly() {
    Map<String, String>? kept;
    _json.readObject((key) {
      if (key.toLowerCase() == 'async_reg' || (keepNetSource && key == 'src')) {
        (kept ??= <String, String>{})[key] = _json.readScalarAsString();
      } else {
        _json.skipValue();
      }
    });
    return kept ?? const <String, String>{};
  }

  Map<String, String> _readAttributes() {
    final out = <String, String>{};
    _json.readObject((key) => out[key] = _json.readScalarAsString());
    return out;
  }

  /// A cell's parameters, keeping `ARST_VALUE` only: the value an `$adff`
  /// takes on its asynchronous reset, which tells a reset from a set in the
  /// `cdc/async-reset-from-logic` message. With [keepType], `TYPE` too: what
  /// kind of scope a `$scopeinfo` cell records (`module` for an instance).
  Map<String, String> _readArstValueOnly({bool keepType = false}) {
    Map<String, String>? kept;
    _json.readObject((key) {
      if (key == 'ARST_VALUE' || (keepType && key == 'TYPE')) {
        (kept ??= <String, String>{})[key] = _json.readScalarAsString();
      } else {
        _json.skipValue();
      }
    });
    return kept ?? const <String, String>{};
  }

  /// A cell's attributes, keeping `src` only: the one the analysis reads, and
  /// on a flattened design the others (`hdlname`, `module_not_derived`, …)
  /// are most of the bytes. With [keepScope], `module` and `hdlname` too:
  /// for a `$scopeinfo` cell, the module an instance path is an instance of
  /// (see `CdcEngine.instanceModulesOf`).
  Map<String, String> _readSrcOnly({bool keepScope = false}) {
    Map<String, String>? kept;
    _json.readObject((key) {
      if (key == 'src' ||
          (keepScope && (key == 'module' || key == 'hdlname'))) {
        (kept ??= <String, String>{})[key] = _json.readScalarAsString();
      } else {
        _json.skipValue();
      }
    });
    return kept ?? const <String, String>{};
  }

  bool _readHideName() {
    final value = _json.readScalar();
    if (value == null) return false;
    if (value is int) return value != 0;
    throw const FormatException('`hide_name` is not an integer');
  }

  List<BitRef> _readBits() {
    final bits = <BitRef>[];
    _json.readArray(() {
      final value = _json.readScalar();
      if (value is int && value >= 0) {
        bits.add(_netBit(value));
      } else {
        final bit = BitRef.fromJson(value);
        bits.add(bit is NetBit && bit.netId >= 0 ? _netBit(bit.netId) : bit);
      }
    });
    return bits;
  }

  NetBit _netBit(int id) {
    if (id >= _netBits.length) {
      _netBits.length = id + 1 > _netBits.length * 2
          ? id + 1
          : _netBits.length * 2;
    }
    return _netBits[id] ??= NetBit(id);
  }

  String _intern(String value) => _interned.putIfAbsent(value, () => value);

  /// The `top` / `blackbox` attribute test `Module.isTop` applies.
  static bool _isSet(String? raw) {
    if (raw == null || raw.isEmpty) return false;
    for (final code in raw.codeUnits) {
      if (code != 0x30) return true;
    }
    return false;
  }
}
