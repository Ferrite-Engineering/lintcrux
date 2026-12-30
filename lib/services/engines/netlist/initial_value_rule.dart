// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:io' show File;

import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/yosys/yosys_json_pull_reader.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';

// The `netlist/initial-value` rule (lintcrux#71), over the netlist Yosys
// writes straight after `proc`.
//
// Yosys keeps an initial value as an `init` attribute on the wire it was
// given to: a declaration initializer (`logic [3:0] cnt = '0;`, an output
// port's `= 1'b0`) and a value set in an `initial` block (`initial flag =
// 1'b1;`) both end there once `proc` has run. Memory contents are not wires:
// a ROM's array initializer or `$readmemh` becomes a `$meminit` cell on a
// memory. Parameters, net declaration assignments (`wire w = a + 1;`) and
// automatic variables never carry `init`. So the rule is one finding per
// design wire that keeps an `init` with a defined bit, and three filters say
// what is not one; each has a mutation test
// (test/services/engines/netlist/initial_value_mutation_test.dart).

/// A wire with an `init` attribute, as the netlist has it.
@immutable
class ScannedInitWire {
  /// Creates the record.
  const ScannedInitWire({
    required this.module,
    required this.name,
    required this.init,
    this.hidden = false,
    this.src,
    this.portDirection,
  });

  /// The module the wire is in, as Yosys names it.
  final String module;

  /// The wire's name in that module (`cnt`; `u_rx.cnt` in a design
  /// yosys-slang flattened while reading).
  final String name;

  /// The `init` value, most significant bit first, as Yosys writes it
  /// (`0000`, `1x0x`).
  final String init;

  /// Whether Yosys named the wire itself (`hide_name`, a `$` name): a
  /// temporary, or a subroutine's local the built-in reader lowered
  /// (`$func$...`), never a signal of the design.
  final bool hidden;

  /// The wire's `src` attribute: where it is declared.
  final String? src;

  /// `input`, `output` or `inout` when the wire is a port of [module].
  final String? portDirection;
}

/// A memory whose contents the design sets (a `$meminit` cell names it).
@immutable
class ScannedMemoryContents {
  /// Creates the record.
  const ScannedMemoryContents({
    required this.module,
    required this.memory,
    this.src,
  });

  /// The module holding the memory.
  final String module;

  /// The memory's name.
  final String memory;

  /// The memory's `src` attribute.
  final String? src;
}

/// What [InitialValueReader] keeps of a netlist.
@immutable
class InitialValueScan {
  /// Creates the scan.
  const InitialValueScan({
    required this.wires,
    required this.memories,
    required this.instancePaths,
  });

  /// Every wire with an `init` attribute, in document order.
  final List<ScannedInitWire> wires;

  /// Every memory with contents, in document order. Read so that the rule's
  /// memory filter is a decision with a test, not an accident of what was
  /// read.
  final List<ScannedMemoryContents> memories;

  /// For each module reached from the top, its instance path when the design
  /// instantiates it exactly once (`top` for the top module, `top.u_rx` for
  /// a module instantiated once as `u_rx`). A module with several instances
  /// has none.
  final Map<String, String> instancePaths;
}

/// One `netlist/initial-value` finding.
@immutable
class InitialValueFinding {
  /// Creates the finding.
  const InitialValueFinding({
    required this.module,
    required this.signal,
    required this.init,
    this.span,
    this.portDirection,
    this.mergeKey,
  });

  /// The module the signal is in.
  final String module;

  /// The signal's name in [module].
  final String signal;

  /// The start value as a Verilog literal: `4'b0000`, `1'b1`.
  final String init;

  /// Where the signal is declared, or `null` when Yosys recorded no `src`.
  final CdcSourceSpan? span;

  /// `input`, `output` or `inout` when the signal is a port.
  final String? portDirection;

  /// `init/signal:<instance path>.<signal>`, when the module has a unique
  /// instance path; the key Verilator's `PROCASSINIT` on the same signal
  /// carries (see `procAssInitMergeKey`).
  final String? mergeKey;
}

/// The `netlist/initial-value` rule.
abstract final class InitialValueRule {
  /// The merge-key topic: an initial value.
  static const String mergeTopic = 'init';

  /// The **init filter**: [wire] has an initial value only when its `init`
  /// has at least one defined bit. Yosys writes an all-`x` init for a
  /// value that says nothing about the start state.
  static bool hasDefinedInit(ScannedInitWire wire) =>
      wire.init.contains('0') || wire.init.contains('1');

  /// The **automatic filter**: [wire] is a signal of the design, not a name
  /// Yosys made. A subroutine's automatic variables are not wires of the
  /// design at all; where a reader lowers one into a wire, it is a hidden
  /// `$` name (`$func$...`).
  static bool isDesignSignal(ScannedInitWire wire) =>
      !wire.hidden && !wire.name.startsWith(r'$');

  /// The findings for [scan].
  ///
  /// Memory contents are never findings (the **memory filter**): a ROM's
  /// contents are the design, not a start value a reset should give.
  ///
  /// [definedInit], [designSignal] and [reportMemoryContents] exist for the
  /// mutation proof only; every caller leaves them at their defaults.
  static List<InitialValueFinding> findings(
    InitialValueScan scan, {
    @visibleForTesting
    bool Function(ScannedInitWire) definedInit = hasDefinedInit,
    @visibleForTesting
    bool Function(ScannedInitWire) designSignal = isDesignSignal,
    @visibleForTesting bool reportMemoryContents = false,
  }) {
    final out = <InitialValueFinding>[];
    for (final wire in scan.wires) {
      if (!definedInit(wire) || !designSignal(wire)) continue;
      out.add(
        InitialValueFinding(
          module: wire.module,
          signal: wire.name,
          init: verilogLiteral(wire.init),
          span: CdcSourceSpan.parse(wire.src),
          portDirection: wire.portDirection,
          mergeKey: mergeKeyFor(scan.instancePaths[wire.module], wire.name),
        ),
      );
    }
    if (reportMemoryContents) {
      for (final memory in scan.memories) {
        out.add(
          InitialValueFinding(
            module: memory.module,
            signal: memory.memory,
            init: '',
            span: CdcSourceSpan.parse(memory.src),
          ),
        );
      }
    }
    return out;
  }

  /// The merge key for [signal] under [instancePath], or `null` without a
  /// unique path or when the name cannot form a valid key.
  static String? mergeKeyFor(String? instancePath, String signal) {
    if (instancePath == null) return null;
    final key = '$mergeTopic/signal:$instancePath.$signal';
    return MergeKey.isValid(key) ? key : null;
  }

  /// [bits] (most significant first) as a sized binary Verilog literal.
  static String verilogLiteral(String bits) => "${bits.length}'b$bits";
}

/// Reads what [InitialValueRule] needs from a Yosys `write_json` document,
/// streaming: the wires with an `init`, the memories a `$meminit` cell
/// fills, each module's ports and the instances that link the modules.
/// Nothing else is kept, so a large netlist costs one pass and little
/// memory.
///
/// Malformed or truncated input throws [FormatException].
class InitialValueReader {
  /// Creates a reader. No state.
  const InitialValueReader();

  /// Reads [file]. [topModule] names the top; without it, the module whose
  /// `top` attribute is set.
  InitialValueScan readFile(File file, {String? topModule}) {
    final handle = file.openSync();
    try {
      return _Scanner(JsonPullReader(FileJsonChunks(handle))).read(topModule);
    } finally {
      handle.closeSync();
    }
  }

  /// Reads [json], a document already in memory.
  InitialValueScan readString(String json, {String? topModule}) =>
      _Scanner(JsonPullReader(StringJsonChunks(json))).read(topModule);
}

class _ScannedModule {
  _ScannedModule(this.name);

  final String name;
  bool top = false;
  final Map<String, String> ports = <String, String>{};
  final List<(String instance, String type)> instances = <(String, String)>[];
  final List<_RawWire> wires = <_RawWire>[];
  final Map<String, String?> memorySrc = <String, String?>{};
  final List<String> filledMemories = <String>[];
}

class _RawWire {
  _RawWire(this.name, this.init, this.hidden, this.src);

  final String name;
  final String init;
  final bool hidden;
  final String? src;
}

class _Scanner {
  _Scanner(this._json);

  final JsonPullReader _json;

  InitialValueScan read(String? topModule) {
    final modules = <String, _ScannedModule>{};
    _json.readObject((key) {
      if (key == 'modules') {
        _json.readObject((name) {
          try {
            modules[name] = _readModule(name);
          } on FormatException catch (e) {
            throw FormatException('module "$name": ${e.message}');
          }
        });
      } else {
        _json.skipValue();
      }
    });
    _json.expectEnd();

    final wires = <ScannedInitWire>[];
    final memories = <ScannedMemoryContents>[];
    for (final module in modules.values) {
      for (final w in module.wires) {
        wires.add(
          ScannedInitWire(
            module: module.name,
            name: w.name,
            init: w.init,
            hidden: w.hidden,
            src: w.src,
            portDirection: module.ports[w.name],
          ),
        );
      }
      for (final memory in module.filledMemories) {
        memories.add(
          ScannedMemoryContents(
            module: module.name,
            memory: memory,
            src: module.memorySrc[memory],
          ),
        );
      }
    }
    return InitialValueScan(
      wires: List<ScannedInitWire>.unmodifiable(wires),
      memories: List<ScannedMemoryContents>.unmodifiable(memories),
      instancePaths: Map<String, String>.unmodifiable(
        _instancePaths(modules, topModule),
      ),
    );
  }

  /// Unique instance paths from the top down.
  ///
  /// The hierarchy is a DAG, so the modules are visited parents first and
  /// each counts the paths that reach it, stopping at two: a module is
  /// reached once exactly when one instance in a module reached once
  /// reaches it. A module reached by two paths has none, and so has every
  /// module below it.
  static Map<String, String> _instancePaths(
    Map<String, _ScannedModule> modules,
    String? topModule,
  ) {
    final top = topModule != null && modules.containsKey(topModule)
        ? modules[topModule]
        : modules.values.where((m) => m.top).firstOrNull;
    if (top == null) return const <String, String>{};

    // Reverse post-order from the top: every parent before its children.
    final order = <_ScannedModule>[];
    final seen = <String>{};
    void walk(_ScannedModule module) {
      if (!seen.add(module.name)) return;
      for (final (_, type) in module.instances) {
        final child = modules[type];
        if (child != null) walk(child);
      }
      order.add(module);
    }

    walk(top);

    final count = <String, int>{top.name: 1};
    final path = <String, String>{top.name: top.name};
    for (final module in order.reversed) {
      final reached = count[module.name] ?? 0;
      for (final (instance, type) in module.instances) {
        if (!modules.containsKey(type)) continue;
        final total = (count[type] ?? 0) + reached;
        count[type] = total > 2 ? 2 : total;
        if (total == 1) path[type] = '${path[module.name]}.$instance';
      }
    }
    return <String, String>{
      for (final entry in path.entries)
        if (count[entry.key] == 1) entry.key: entry.value,
    };
  }

  _ScannedModule _readModule(String name) {
    final module = _ScannedModule(name);
    _json.readObject((key) {
      switch (key) {
        case 'attributes':
          _json.readObject((attr) {
            final value = _json.readScalarAsString();
            if (attr == 'top') module.top = _isSet(value);
          });
        case 'ports':
          _json.readObject((port) {
            _json.readObject((field) {
              if (field == 'direction') {
                module.ports[port] = _json.readString();
              } else {
                _json.skipValue();
              }
            });
          });
        case 'cells':
          _json.readObject((cell) => _readCell(module, cell));
        case 'memories':
          _json.readObject((memory) {
            String? src;
            _json.readObject((field) {
              if (field == 'attributes') {
                _json.readObject((attr) {
                  final value = _json.readScalarAsString();
                  if (attr == 'src') src = value;
                });
              } else {
                _json.skipValue();
              }
            });
            module.memorySrc[memory] = src;
          });
        case 'netnames':
          _json.readObject((net) => _readNet(module, net));
        default:
          _json.skipValue();
      }
    });
    return module;
  }

  void _readCell(_ScannedModule module, String cell) {
    String? type;
    String? memid;
    _json.readObject((field) {
      switch (field) {
        case 'type':
          type = _json.readString();
        case 'parameters':
          _json.readObject((param) {
            final value = _json.readScalarAsString();
            if (param == 'MEMID') memid = value;
          });
        default:
          _json.skipValue();
      }
    });
    final t = type;
    if (t == null) throw FormatException('cell "$cell": `type` is missing');
    if (t.startsWith(r'$meminit')) {
      // MEMID is the memory's name with Yosys's leading backslash.
      final id = memid;
      if (id != null) {
        final name = id.startsWith(r'\') ? id.substring(1) : id;
        if (!module.filledMemories.contains(name)) {
          module.filledMemories.add(name);
        }
      }
    } else if (!t.startsWith(r'$')) {
      module.instances.add((cell, t));
    }
  }

  void _readNet(_ScannedModule module, String net) {
    var hidden = false;
    String? init;
    String? src;
    _json.readObject((field) {
      switch (field) {
        case 'hide_name':
          final value = _json.readScalar();
          hidden = value is int && value != 0;
        case 'attributes':
          _json.readObject((attr) {
            switch (attr) {
              case 'init':
                init = _initBits(_json.readScalar());
              case 'src':
                src = _json.readScalarAsString();
              default:
                _json.skipValue();
            }
          });
        default:
          _json.skipValue();
      }
    });
    final value = init;
    if (value != null) module.wires.add(_RawWire(net, value, hidden, src));
  }

  /// An `init` value as bits, most significant first. Yosys writes a bit
  /// string (`0000`); with `-compat-int`, or from an older release, a value
  /// of at most 32 bits can be a plain number, whose width is then unknown
  /// and taken as the bits it needs.
  static String? _initBits(Object? value) => switch (value) {
    final String s when s.isNotEmpty => s,
    final int i when i >= 0 => i.toRadixString(2),
    _ => null,
  };

  /// Yosys writes the `top` attribute as a 32-character binary string, `1`
  /// in the last place, and as a plain `1` in older releases.
  static bool _isSet(String raw) {
    for (final code in raw.codeUnits) {
      if (code != 0x30) return true;
    }
    return false;
  }
}
