// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/constraints/constraint_checks.dart';
import 'package:lintcrux/services/engines/constraints/constraint_design.dart';
import 'package:lintcrux/services/engines/constraints/constraint_model.dart';
import 'package:lintcrux/services/violations/finding_merge.dart';
import 'package:meta/meta.dart';

// Pure Dart: no Flutter, no dart:io. The clock coverage checks of the
// `constraints` engine: which declared clock reaches each sequential cell,
// read over the flattened netlist the CDC engine analyses (the same `flatten`
// elaboration, the same register cells, buffers merged the same way) and
// the clocks, generated clocks, clock groups and false paths the SDC and XDC
// files declare.

/// What a Xilinx clock primitive does with a clock.
enum ClockPrimitiveKind {
  /// A buffer: the clock on its input is the clock on its output.
  buffer,

  /// A clock multiplexer: either input's clock is on its output.
  mux,

  /// A clock generator (MMCM, PLL): each output carries a clock the tool
  /// derives from the input clock, as Vivado derives a generated clock for
  /// each MMCM and PLL output.
  generator,
}

/// One Xilinx clock primitive's clock pins.
@immutable
class ClockPrimitive {
  /// Creates an entry.
  const ClockPrimitive(this.kind, this.clockInputs, this.outputs);

  /// What it does with a clock.
  final ClockPrimitiveKind kind;

  /// The input pins that take a clock. Every other input (a select, an
  /// enable, a feedback clock) carries none.
  final List<String> clockInputs;

  /// The output pins that carry a clock.
  final List<String> outputs;
}

const List<String> _mmcmOutputs = <String>[
  'CLKOUT0', 'CLKOUT0B', 'CLKOUT1', 'CLKOUT1B', 'CLKOUT2', 'CLKOUT2B', //
  'CLKOUT3', 'CLKOUT3B', 'CLKOUT4', 'CLKOUT5', 'CLKOUT6', 'CLKFBOUT',
  'CLKFBOUTB',
];

const List<String> _plle2Outputs = <String>[
  'CLKOUT0', 'CLKOUT1', 'CLKOUT2', 'CLKOUT3', 'CLKOUT4', 'CLKOUT5', //
  'CLKFBOUT',
];

const List<String> _plle34Outputs = <String>[
  'CLKOUT0', 'CLKOUT0B', 'CLKOUT1', 'CLKOUT1B', 'CLKOUTPHY', 'CLKFBOUT', //
];

/// The Xilinx clock primitives the clock checks know, by cell type.
///
/// Vendor primitives are black boxes to LintCrux: a cell of a type no module
/// of the design defines. This table is all the checks know about the ones
/// it lists, and it covers only how a clock passes through them:
///
/// - input buffers IBUF, IBUFG, IBUFDS and IBUFGDS (I to O), global and
///   horizontal clock buffers BUFG, BUFGCE, BUFGCE_1, BUFH and BUFHCE (I to
///   O; CE is an enable, not a clock);
/// - clock multiplexers BUFGMUX, BUFGMUX_1, BUFGMUX_CTRL and BUFGCTRL (I0
///   and I1 to O; S, S0, S1, CE0, CE1, IGNORE0 and IGNORE1 are controls);
/// - clock generators MMCME2, MMCME3, MMCME4, PLLE2, PLLE3 and PLLE4, the
///   _ADV and _BASE forms (CLKIN1 and CLKIN2, or CLKIN, to every CLKOUT and
///   CLKFBOUT pin, each a clock derived from the input clock).
///
/// Not covered: dividing buffers (BUFR, BUFGCE_DIV), regional and I/O
/// buffers (BUFIO, BUFMR), transceiver clocks (BUFG_GT), the 7-series DCM,
/// and every other vendor's primitives. A clock that passes through one of
/// those, or through any other black box, does not reach the far side: a
/// create_clock or create_generated_clock on the black box's output pin
/// declares it.
const Map<String, ClockPrimitive> kXilinxClockPrimitives =
    <String, ClockPrimitive>{
      'IBUF': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'IBUFG': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'IBUFDS': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'IBUFGDS': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'BUFG': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'BUFGCE': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'BUFGCE_1': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'BUFH': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'BUFHCE': ClockPrimitive(ClockPrimitiveKind.buffer, ['I'], ['O']),
      'BUFGMUX': ClockPrimitive(ClockPrimitiveKind.mux, ['I0', 'I1'], ['O']),
      'BUFGMUX_1': ClockPrimitive(ClockPrimitiveKind.mux, ['I0', 'I1'], ['O']),
      'BUFGMUX_CTRL': ClockPrimitive(
        ClockPrimitiveKind.mux,
        ['I0', 'I1'],
        ['O'],
      ),
      'BUFGCTRL': ClockPrimitive(ClockPrimitiveKind.mux, ['I0', 'I1'], ['O']),
      'MMCME2_ADV': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1', 'CLKIN2'],
        _mmcmOutputs,
      ),
      'MMCME2_BASE': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1'],
        _mmcmOutputs,
      ),
      'MMCME3_ADV': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1', 'CLKIN2'],
        _mmcmOutputs,
      ),
      'MMCME3_BASE': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1'],
        _mmcmOutputs,
      ),
      'MMCME4_ADV': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1', 'CLKIN2'],
        _mmcmOutputs,
      ),
      'MMCME4_BASE': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1'],
        _mmcmOutputs,
      ),
      'PLLE2_ADV': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1', 'CLKIN2'],
        _plle2Outputs,
      ),
      'PLLE2_BASE': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN1'],
        _plle2Outputs,
      ),
      'PLLE3_ADV': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN'],
        _plle34Outputs,
      ),
      'PLLE3_BASE': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN'],
        _plle34Outputs,
      ),
      'PLLE4_ADV': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN'],
        _plle34Outputs,
      ),
      'PLLE4_BASE': ClockPrimitive(
        ClockPrimitiveKind.generator,
        ['CLKIN'],
        _plle34Outputs,
      ),
    };

/// Whether two clocks are related, so a pin both reach, or a clock
/// multiplexer that selects between them, needs nothing more.
typedef ClockRelation = bool Function(String a, String b);

/// The most net bits the checks visit in one backward or forward walk. A
/// design past it is not judged by clock rather than judged by part of its
/// clock tree.
const int kMaxClockWalkSteps = 2000000;

/// The longest list of names one clock message spells out.
const int kMaxListedClockNames = 6;

/// The clock coverage findings for [module], the flattened top module of
/// the design, against the SDC and XDC files among [files].
///
/// - `no-clock`: a sequential cell whose clock pin no declared or generated
///   clock reaches, one finding per set of sources its clock comes from;
///   `undriven-clock` when the clock net has no driver at all.
/// - `clock-mux-in-fabric`: a multiplexer in logic (`$mux`, `$pmux`) that
///   selects between two clock signals on their way to a clock pin.
/// - `clock-mux-unclocked-input`: an input of a clock-buffer multiplexer
///   (BUFGMUX, BUFGCTRL) that no clock reaches.
/// - `clock-mux-unconstrained`: a clock-buffer multiplexer between two
///   clocks with neither one generated clock per input, related to each
///   other, nor a clock group or false paths between its input clocks.
/// - `multiple-clocks`: a clock pin two clocks reach with no clock group or
///   false paths between them, when no multiplexer finding above already
///   covers it.
/// - `clock-coverage-incomplete`: a note naming what the files declare that
///   LintCrux cannot resolve to objects (a `-filter`, an `-of_objects`);
///   with it only the checks that need no constraint (the fabric multiplexer
///   and the undriven clock) are made.
///
/// [related] and [propagates] exist for the mutation proof
/// (`test/services/engines/constraints/clock_coverage_mutation_test.dart`),
/// which runs a deliberately broken relation and propagation through this
/// function; every caller leaves them `null`.
List<ConstraintFinding> checkClockCoverage({
  required Module module,
  required List<ParsedConstraintFile> files,
  NameMatcher matcher = matchObjectName,
  @visibleForTesting ClockRelation? related,
  @visibleForTesting bool Function(Cell cell)? propagates,
}) {
  final tcl = <ParsedConstraintFile>[
    for (final f in files)
      if (f.format.isTcl) f,
  ];
  if (tcl.isEmpty) return const <ConstraintFinding>[];
  final graph = _ClockGraph(CdcDomainAnalysis.withoutBuffers(module));
  final constraints = _ClockConstraints.read(tcl, graph, matcher);
  final relation = related ?? constraints.related;
  final clocks = graph.propagate(
    constraints.declaredAt,
    passes: propagates ?? (_) => true,
  );
  return _Checker(
    graph: graph,
    constraints: constraints,
    clocks: clocks,
    related: relation,
  ).run();
}

// ---------------------------------------------------------------------------
// The netlist as a clock graph
// ---------------------------------------------------------------------------

/// Where a net bit comes from.
sealed class _Driver {
  const _Driver();
}

final class _PortDriver extends _Driver {
  const _PortDriver();
}

final class _CellDriver extends _Driver {
  const _CellDriver(this.cell, this.port, this.index);
  final Cell cell;
  final String port;
  final int index;
}

/// A sequential cell and its clock pin.
class _ClockPin {
  const _ClockPin(this.cell, this.bit);
  final Cell cell;
  final BitRef bit;
}

/// The kinds of source a clock pin's clock can come from, read backward
/// through logic and clock buffers.
enum _RootKind {
  port,
  undriven,
  constant,
  register,
  blackBox,
  logic,
  coveredMux,
}

@immutable
class _Root {
  const _Root(this.kind, this.name, {this.cell, this.pin});
  final _RootKind kind;
  final String name;
  final Cell? cell;
  final String? pin;

  @override
  bool operator ==(Object other) =>
      other is _Root && other.kind == kind && other.name == name;

  @override
  int get hashCode => Object.hash(kind, name);

  String get key => '${kind.name}:$name';
}

/// The combinational cell types a clock passes through (as a timing tool
/// propagates a clock through a LUT), with how each output bit depends on
/// the inputs. Registers, latches, memories and cells of any other type stop
/// a clock.
const Set<String> _bitwiseTypes = <String>{
  r'$not', r'$pos', r'$and', r'$or', r'$xor', r'$xnor', r'$bweqx', //
  r'$_BUF_', r'$_NOT_', r'$_AND_', r'$_NAND_', r'$_OR_', r'$_NOR_',
  r'$_XOR_', r'$_XNOR_', r'$_ANDNOT_', r'$_ORNOT_', r'$_AOI3_', r'$_OAI3_',
  r'$_AOI4_', r'$_OAI4_',
};

/// Multiplexers: their select inputs pass a clock (a timing arc) but are
/// never where a clock signal comes from.
const Set<String> _muxTypes = <String>{
  r'$mux', r'$pmux', r'$bwmux', r'$_MUX_', r'$_NMUX_', r'$bmux', //
};

const Set<String> _otherCombTypes = <String>{
  r'$reduce_and', r'$reduce_or', r'$reduce_xor', r'$reduce_xnor', //
  r'$reduce_bool', r'$logic_not', r'$logic_and', r'$logic_or', r'$eq',
  r'$ne', r'$eqx', r'$nex', r'$lt', r'$le', r'$ge', r'$gt', r'$add',
  r'$sub', r'$neg', r'$shl', r'$shr', r'$sshl', r'$sshr', r'$shift',
  r'$shiftx', r'$lut', r'$sop', r'$demux', r'$tribuf', r'$_TBUF_',
};

/// The select ports of [type].
Set<String> _selectPorts(String type) => switch (type) {
  r'$bwmux' => const <String>{},
  _ when _muxTypes.contains(type) => const <String>{'S'},
  _ => const <String>{},
};

bool _isCombinational(String type) =>
    _bitwiseTypes.contains(type) ||
    _muxTypes.contains(type) ||
    _otherCombTypes.contains(type);

/// Whether [value] is a Yosys parameter that is set (a binary string with a
/// one, or a non-zero integer).
bool _parameterSet(String? value) {
  if (value == null || value.isEmpty) return false;
  return value.codeUnits.any((c) => c != 0x30 && c != 0x20);
}

/// The clock pin of a sequential cell, or `null` for any other cell.
String? _clockPinOf(Cell cell) {
  final type = cell.type;
  if (CdcDomainAnalysis.isRegister(type) || type.startsWith(r'$dffsr')) {
    return 'CLK';
  }
  if (type.startsWith(r'$dlatch') || type.startsWith(r'$adlatch')) {
    return 'EN';
  }
  if (type.startsWith(r'$_DFF') ||
      type.startsWith(r'$_SDFF') ||
      type.startsWith(r'$_ALDFF') ||
      type.startsWith(r'$_DFFSR')) {
    return 'C';
  }
  if (type.startsWith(r'$_DLATCH')) return 'E';
  if (type.startsWith(r'$memwr') || type.startsWith(r'$memrd')) {
    return _parameterSet(cell.parameters['CLK_ENABLE']) ? 'CLK' : null;
  }
  return null;
}

/// Ports a cell drives when the netlist gives no port directions.
const Set<String> _defaultOutputs = <String>{
  'Y', 'Q', 'X', 'CO', 'DATA', 'RD_DATA', 'O', //
};

class _ClockGraph {
  _ClockGraph(this.module) {
    for (final port in module.ports.values) {
      if (port.direction == PortDirection.input ||
          port.direction == PortDirection.inout) {
        for (final bit in port.bits) {
          if (bit is NetBit) drivers[bit.netId] = const _PortDriver();
        }
      }
    }
    for (final cell in module.cells.values) {
      for (final MapEntry(key: port, value: bits) in cell.connections.entries) {
        if (_isOutput(cell, port)) {
          for (var i = 0; i < bits.length; i++) {
            final bit = bits[i];
            if (bit is NetBit) {
              drivers.putIfAbsent(bit.netId, () => _CellDriver(cell, port, i));
            }
          }
        } else {
          for (final bit in bits) {
            if (bit is NetBit) {
              (readers[bit.netId] ??= <Cell>[]).add(cell);
            }
          }
        }
      }
      final pin = _clockPinOf(cell);
      final bits = pin == null ? null : cell.connections[pin];
      if (bits != null && bits.isNotEmpty) {
        clockPins.add(_ClockPin(cell, bits.first));
      }
    }
    for (final net in module.nets.values) {
      if (net.hideName || net.name.startsWith(r'$')) continue;
      final isPort = module.ports.containsKey(net.name);
      for (var i = 0; i < net.bits.length; i++) {
        final bit = net.bits[i];
        if (bit is! NetBit) continue;
        final label = net.width > 1
            ? '${net.name}[${net.hdlIndex(i)}]'
            : net.name;
        final current = _names[bit.netId];
        if (current == null || _better(isPort, label, current.$1, current.$2)) {
          _names[bit.netId] = (isPort, label);
        }
      }
    }
  }

  final Module module;

  /// The driver of each net bit: a top-level input, or a cell output.
  final Map<int, _Driver> drivers = <int, _Driver>{};

  /// The cells that read each net bit.
  final Map<int, List<Cell>> readers = <int, List<Cell>>{};

  /// Every sequential cell with a connected clock pin.
  final List<_ClockPin> clockPins = <_ClockPin>[];

  final Map<int, (bool, String)> _names = <int, (bool, String)>{};

  /// Whether a bit's name [label] (a port's when [isPort]) is a better name
  /// than [other]: a port first, then the shorter, then the first in order.
  static bool _better(bool isPort, String label, bool otherPort, String other) {
    if (isPort != otherPort) return isPort;
    if (label.length != other.length) return label.length < other.length;
    return label.compareTo(other) < 0;
  }

  static bool _isOutput(Cell cell, String port) {
    final direction = cell.portDirections[port];
    if (direction != null) return direction == PortDirection.output;
    final primitive = kXilinxClockPrimitives[cell.type];
    if (primitive != null) return primitive.outputs.contains(port);
    return _defaultOutputs.contains(port);
  }

  /// The RTL name of [bit] (a port's name first), or `null` when no named
  /// net carries it.
  String? nameOf(BitRef bit) => bit is NetBit ? _names[bit.netId]?.$2 : null;

  /// The name of [bit] for a message.
  String labelOf(BitRef bit) => switch (bit) {
    NetBit(:final netId) => _names[netId]?.$2 ?? 'net $netId',
    ConstantBit(:final value) => 'constant ${value.name}',
  };

  /// The bits of [cell]'s inputs that feed bit [index] of output [port], and
  /// whether each is a select.
  Iterable<(BitRef, bool)> feeding(Cell cell, String port, int index) sync* {
    final type = cell.type;
    final primitive = kXilinxClockPrimitives[type];
    if (primitive != null) {
      for (final pin in primitive.clockInputs) {
        final bits = cell.connections[pin];
        if (bits != null && bits.isNotEmpty) yield (bits.first, false);
      }
      return;
    }
    if (!_isCombinational(type)) return;
    final selects = _selectPorts(type);
    final width = (cell.connections[port] ?? const <BitRef>[]).length;
    for (final MapEntry(key: input, value: bits) in cell.connections.entries) {
      if (_isOutput(cell, input)) continue;
      final select = selects.contains(input);
      if (select) {
        for (final b in bits) {
          yield (b, true);
        }
      } else if (_bitwiseTypes.contains(type) || type == r'$mux') {
        if (bits.length == 1 && width > 1 && type != r'$mux') {
          yield (bits.first, false);
        } else if (index < bits.length) {
          yield (bits[index], false);
        }
      } else if (type == r'$pmux' && input == 'B' && width > 0) {
        for (var j = index; j < bits.length; j += width) {
          yield (bits[j], false);
        }
      } else if (type == r'$pmux' && input == 'A') {
        if (index < bits.length) yield (bits[index], false);
      } else {
        for (final b in bits) {
          yield (b, false);
        }
      }
    }
  }

  /// The clocks on every net bit: [declared] where the files declare a
  /// clock, then forward through combinational cells and the clock
  /// primitives of [kXilinxClockPrimitives]. A bit where a clock is declared
  /// carries only the clocks declared there: a create_clock or
  /// create_generated_clock on a point replaces what reaches it from
  /// upstream.
  ///
  /// [passes] decides per cell whether a clock goes through it at all (the
  /// mutation proof's seam).
  Map<int, Set<String>> propagate(
    Map<int, Set<String>> declared, {
    required bool Function(Cell cell) passes,
  }) {
    final clocks = <int, Set<String>>{
      for (final e in declared.entries) e.key: <String>{...e.value},
    };
    final work = <Cell>[];
    final queued = <Cell>{};
    void enqueueReaders(int bit) {
      for (final cell in readers[bit] ?? const <Cell>[]) {
        if (queued.add(cell)) work.add(cell);
      }
    }

    declared.keys.forEach(enqueueReaders);
    Set<String> clocksOf(BitRef bit) => bit is NetBit
        ? clocks[bit.netId] ?? const <String>{}
        : const <String>{};

    var steps = 0;
    while (work.isNotEmpty && steps++ < kMaxClockWalkSteps) {
      final cell = work.removeLast();
      queued.remove(cell);
      if (!passes(cell)) continue;
      final primitive = kXilinxClockPrimitives[cell.type];
      final outputs = <(BitRef, Set<String>)>[];
      if (primitive != null) {
        final incoming = <String>{
          for (final pin in primitive.clockInputs)
            ...clocksOf(
              (cell.connections[pin] ?? const <BitRef>[]).firstOrNull ??
                  const ConstantBit(ConstantBitValue.x),
            ),
        };
        if (incoming.isEmpty) continue;
        for (final pin in primitive.outputs) {
          final bits = cell.connections[pin];
          if (bits == null || bits.isEmpty) continue;
          final out = primitive.kind == ClockPrimitiveKind.generator
              ? <String>{derivedClockName(cell.name, pin)}
              : incoming;
          if (primitive.kind == ClockPrimitiveKind.generator) {
            derivedMasters[derivedClockName(cell.name, pin)] = incoming;
          }
          outputs.add((bits.first, out));
        }
      } else if (_isCombinational(cell.type)) {
        for (final MapEntry(key: port, value: bits)
            in cell.connections.entries) {
          if (!_isOutput(cell, port)) continue;
          for (var i = 0; i < bits.length; i++) {
            final incoming = <String>{
              for (final (b, _) in feeding(cell, port, i)) ...clocksOf(b),
            };
            if (incoming.isNotEmpty) outputs.add((bits[i], incoming));
          }
        }
      }
      for (final (bit, incoming) in outputs) {
        if (bit is! NetBit || declared.containsKey(bit.netId)) continue;
        final have = clocks[bit.netId] ??= <String>{};
        if (have.containsAll(incoming)) continue;
        have.addAll(incoming);
        enqueueReaders(bit.netId);
      }
    }
    return clocks;
  }

  /// The clocks a generator derives, by derived clock name, with the clocks
  /// each derives from. Filled by [propagate].
  final Map<String, Set<String>> derivedMasters = <String, Set<String>>{};

  /// The sources the clock on [bit] comes from, read backward through
  /// combinational cells (never a multiplexer's select) and the clock
  /// primitives, stopping at the clock multiplexers in [stopAt].
  ///
  /// [cells] collects every cell the walk passes.
  Set<_Root> roots(
    BitRef bit, {
    Set<Cell> stopAt = const <Cell>{},
    Set<Cell>? cells,
  }) {
    final out = <_Root>{};
    final seen = <int>{};
    final stack = <BitRef>[bit];
    var steps = 0;
    while (stack.isNotEmpty && steps++ < kMaxClockWalkSteps) {
      final b = stack.removeLast();
      switch (b) {
        case ConstantBit(:final value):
          out.add(
            value == ConstantBitValue.x || value == ConstantBitValue.z
                ? _Root(_RootKind.undriven, 'constant ${value.name}')
                : _Root(_RootKind.constant, value.name),
          );
          continue;
        case NetBit(:final netId):
          if (!seen.add(netId)) continue;
          final driver = drivers[netId];
          final name = labelOf(b);
          switch (driver) {
            case null:
              out.add(_Root(_RootKind.undriven, name));
            case _PortDriver():
              out.add(_Root(_RootKind.port, name));
            case _CellDriver(:final cell, :final port, :final index):
              cells?.add(cell);
              final primitive = kXilinxClockPrimitives[cell.type];
              if (stopAt.contains(cell)) {
                out.add(_Root(_RootKind.coveredMux, cell.name, cell: cell));
              } else if (primitive != null || _isCombinational(cell.type)) {
                for (final (input, select) in feeding(cell, port, index)) {
                  if (!select) stack.add(input);
                }
              } else if (_clockPinOf(cell) != null) {
                out.add(_Root(_RootKind.register, name, cell: cell));
              } else if (!cell.type.startsWith(r'$')) {
                out.add(
                  _Root(_RootKind.blackBox, name, cell: cell, pin: port),
                );
              } else {
                out.add(_Root(_RootKind.logic, name, cell: cell));
              }
          }
      }
    }
    return out;
  }
}

/// The name LintCrux gives the clock a generator derives on [pin] of cell
/// [cell] (Vivado names it after the net; LintCrux after the pin, so the
/// name is stable).
String derivedClockName(String cell, String pin) => '${_vivado(cell)}/$pin';

/// A flattened Yosys name as Vivado writes it: hierarchy levels joined by
/// `/`.
String _vivado(String name) => name.replaceAll('.', '/');

// ---------------------------------------------------------------------------
// The clock constraints, resolved against the netlist
// ---------------------------------------------------------------------------

class _ClockConstraints {
  _ClockConstraints._();

  /// The clocks declared on each net bit.
  final Map<int, Set<String>> declaredAt = <int, Set<String>>{};

  /// Every clock name the files declare.
  final Set<String> names = <String>{};

  /// The generated clocks, by name.
  final Set<String> generated = <String>{};

  /// For each `set_clock_groups`, its groups' clock names.
  final List<List<Set<String>>> groups = <List<Set<String>>>[];

  /// Each `set_false_path -from <clock> -to <clock>`, as (from, to).
  final Set<(String, String)> falsePaths = <(String, String)>{};

  /// What could not be resolved, for the note.
  final List<String> unresolved = <String>[];

  /// The file and position of the first of [unresolved].
  (String, ConstraintPosition)? firstUnresolved;

  static _ClockConstraints read(
    List<ParsedConstraintFile> files,
    _ClockGraph graph,
    NameMatcher matcher,
  ) {
    final out = _ClockConstraints._();
    final objects = _DesignObjects(graph);
    // Called only for what cannot be resolved: the first one is where the
    // note is reported.
    String where(ParsedConstraintFile f, ConstraintPosition p) {
      out.firstUnresolved ??= (f.path, p);
      return '${_basename(f.path)}:${p.line}';
    }

    // Clocks first, so groups and false paths can match their names.
    for (final file in files) {
      for (final clock in file.result.clocks) {
        final sources = clock.sources;
        if (sources == null) {
          // A virtual clock: a name, no point in the design.
          if (clock.name != null) out.names.add(clock.name!);
          continue;
        }
        final bits = objects.resolve(sources, matcher);
        if (bits == null) {
          out.unresolved.add(
            'the source of the create_clock at ${where(file, clock.position)}',
          );
          continue;
        }
        final name = clock.effectiveName ?? bits.firstName;
        if (name == null) continue;
        out.names.add(name);
        for (final bit in bits.bits) {
          (out.declaredAt[bit] ??= <String>{}).add(name);
        }
      }
      for (final clock in file.result.generatedClocks) {
        final targets = clock.targets;
        if (targets == null) continue;
        final bits = objects.resolve(targets, matcher);
        if (bits == null) {
          out.unresolved.add(
            'the target of the create_generated_clock at '
            '${where(file, clock.position)}',
          );
          continue;
        }
        final name = clock.effectiveName ?? bits.firstName;
        if (name == null) continue;
        out.names.add(name);
        out.generated.add(name);
        for (final bit in bits.bits) {
          (out.declaredAt[bit] ??= <String>{}).add(name);
        }
      }
    }

    for (final file in files) {
      for (final g in file.result.clockGroups) {
        final resolved = <Set<String>>[];
        var ok = true;
        for (final group in g.groups) {
          final names = out._clockNames(group, matcher);
          if (names == null) {
            ok = false;
            break;
          }
          resolved.add(names);
        }
        if (!ok) {
          out.unresolved.add(
            'a group of the set_clock_groups at ${where(file, g.position)}',
          );
          continue;
        }
        out.groups.add(resolved);
      }
      for (final e in file.result.pathExceptions) {
        if (e.kind != PathExceptionKind.falsePath || e.through.isNotEmpty) {
          continue;
        }
        final from = e.from;
        final to = e.to;
        if (from == null || to == null) continue;
        if (!_onlyClocks(from) || !_onlyClocks(to)) continue;
        final a = out._clockNames(from, matcher);
        final b = out._clockNames(to, matcher);
        if (a == null || b == null) {
          out.unresolved.add(
            'a clock of the set_false_path at ${where(file, e.position)}',
          );
          continue;
        }
        for (final x in a) {
          for (final y in b) {
            out.falsePaths.add((x, y));
          }
        }
      }
    }
    return out;
  }

  /// Whether every query of [list] asks for clocks.
  static bool _onlyClocks(ObjectList list) =>
      list.queries.isNotEmpty &&
      list.queries.every((q) => q.kind == ConstraintObjectKind.clock);

  /// The clock names [list] gives (`get_clocks`, `all_clocks`, a bare name),
  /// or `null` when one of its queries cannot be resolved by name.
  Set<String>? _clockNames(ObjectList list, NameMatcher matcher) {
    Set<String>? namesOf(ObjectQuery q) {
      if (q.kind != ConstraintObjectKind.clock && q.kind != null) return null;
      if (q.ofObjects != null || q.filter != null) return null;
      if (q.patterns.isEmpty) return <String>{...names};
      final found = <String>{};
      for (final pattern in q.patterns) {
        for (final name in names) {
          try {
            if (matcher(
              pattern,
              name,
              hierarchical: false,
              regexp: q.regexp,
              nocase: q.nocase,
            )) {
              found.add(name);
            }
          } on FormatException {
            return null;
          }
        }
      }
      return found;
    }

    final out = <String>{};
    for (final q in list.queries) {
      final n = namesOf(q);
      if (n == null) return null;
      out.addAll(n);
    }
    for (final q in list.removed) {
      final n = namesOf(q);
      if (n == null) return null;
      out.removeAll(n);
    }
    return out;
  }

  /// Whether clocks [a] and [b] are related: the same clock, in different
  /// groups of one `set_clock_groups` (a lone group is related to every
  /// clock outside it), or a `set_false_path` between them in both
  /// directions.
  bool related(String a, String b) {
    if (a == b) return true;
    for (final g in groups) {
      if (g.length == 1) {
        final only = g.single;
        if (only.contains(a) != only.contains(b)) return true;
        continue;
      }
      final ia = g.indexWhere((s) => s.contains(a));
      final ib = g.indexWhere((s) => s.contains(b));
      if (ia >= 0 && ib >= 0 && ia != ib) return true;
    }
    return falsePaths.contains((a, b)) && falsePaths.contains((b, a));
  }
}

String _basename(String path) {
  final i = path.lastIndexOf(RegExp(r'[/\\]'));
  return i < 0 ? path : path.substring(i + 1);
}

/// The net bits one object list names.
class _ResolvedBits {
  _ResolvedBits(this.bits, this.firstName);
  final Set<int> bits;
  final String? firstName;
}

/// The design's ports, nets and pins by Vivado's names, as the clock
/// constraints' object queries name them.
class _DesignObjects {
  _DesignObjects(this.graph) {
    final module = graph.module;
    for (final port in module.ports.values) {
      _add(ports, port.name, port.bits, null);
    }
    for (final net in module.nets.values) {
      if (net.hideName || net.name.startsWith(r'$')) continue;
      final name = _vivado(net.name);
      _add(nets, name, net.bits, net);
      // An instance's port after `flatten` is the net `u_sub.clk`: the pin
      // `u_sub/clk` of the instance.
      if (name.contains('/')) _add(pins, name, net.bits, net);
    }
    for (final cell in module.cells.values) {
      if (cell.type.startsWith(r'$')) {
        if (_clockPinOf(cell) == null) continue;
        // A register's Q pin, `<net>_reg/Q`, as Vivado names the cell.
        final q = cell.connections['Q'];
        if (q == null) continue;
        for (final bit in q) {
          final name = graph.nameOf(bit);
          if (name == null || bit is! NetBit) continue;
          final open = name.lastIndexOf('[');
          final reg = open > 0 && name.endsWith(']')
              ? '${name.substring(0, open)}_reg${name.substring(open)}'
              : '${name}_reg';
          pins['${_vivado(reg)}/Q'] = <int>{bit.netId};
        }
        continue;
      }
      if (cell.hideName) continue;
      final cellName = _vivado(cell.name);
      for (final MapEntry(key: port, value: bits) in cell.connections.entries) {
        _add(pins, '$cellName/$port', bits, null);
      }
    }
  }

  final _ClockGraph graph;
  final Map<String, Set<int>> ports = <String, Set<int>>{};
  final Map<String, Set<int>> nets = <String, Set<int>>{};
  final Map<String, Set<int>> pins = <String, Set<int>>{};

  static void _add(
    Map<String, Set<int>> into,
    String name,
    List<BitRef> bits,
    Net? net,
  ) {
    final all = <int>{
      for (final b in bits)
        if (b is NetBit) b.netId,
    };
    (into[name] ??= <int>{}).addAll(all);
    if (bits.length > 1) {
      for (var i = 0; i < bits.length; i++) {
        final b = bits[i];
        if (b is! NetBit) continue;
        final index = net?.hdlIndex(i) ?? i;
        (into['$name[$index]'] ??= <int>{}).add(b.netId);
      }
    }
  }

  /// The bits [list] names, or `null` when one of its queries cannot be
  /// resolved by name (a `-filter`, an `-of_objects`, a regular expression
  /// that does not compile).
  _ResolvedBits? resolve(ObjectList list, NameMatcher matcher) {
    final bits = <int>{};
    String? first;
    for (final q in list.queries) {
      final found = _query(q, matcher);
      if (found == null) return null;
      bits.addAll(found.bits);
      first ??= found.firstName;
    }
    for (final q in list.removed) {
      final found = _query(q, matcher);
      if (found == null) return null;
      bits.removeAll(found.bits);
    }
    return _ResolvedBits(bits, first);
  }

  _ResolvedBits? _query(ObjectQuery q, NameMatcher matcher) {
    if (q.ofObjects != null || q.filter != null) return null;
    final List<Map<String, Set<int>>> pools;
    switch (q.kind) {
      case ConstraintObjectKind.port:
        pools = [ports];
      case ConstraintObjectKind.net:
        pools = [nets];
      case ConstraintObjectKind.pin:
        pools = [pins];
      case null:
        pools = [ports, nets, pins];
      case ConstraintObjectKind.cell ||
          ConstraintObjectKind.clock ||
          ConstraintObjectKind.design:
        return _ResolvedBits(<int>{}, null);
    }
    if (q.command == 'all_inputs' || q.command == 'all_outputs') {
      final want = q.command == 'all_inputs'
          ? PortDirection.input
          : PortDirection.output;
      final bits = <int>{
        for (final port in graph.module.ports.values)
          if (port.direction == want || port.direction == PortDirection.inout)
            for (final b in port.bits)
              if (b is NetBit) b.netId,
      };
      return _ResolvedBits(bits, null);
    }
    final scope = q.scope.isEmpty ? '' : '${q.scope}/';
    final bits = <int>{};
    String? first;
    for (final pattern in q.patterns) {
      final literal =
          !q.regexp &&
          !q.nocase &&
          !q.hierarchical &&
          !hasGlobWildcard(pattern);
      for (final pool in pools) {
        if (literal) {
          final name = '$scope${unescapeGlob(pattern)}';
          final hit = pool[name];
          if (hit != null) {
            bits.addAll(hit);
            first ??= name;
          }
          continue;
        }
        for (final MapEntry(key: full, value: hit) in pool.entries) {
          if (scope.isNotEmpty && !full.startsWith(scope)) continue;
          final name = full.substring(scope.length);
          final bool match;
          try {
            match = matcher(
              pattern,
              name,
              hierarchical: q.hierarchical,
              regexp: q.regexp,
              nocase: q.nocase,
            );
          } on FormatException {
            return null;
          }
          if (!match) continue;
          bits.addAll(hit);
          first ??= full;
        }
      }
    }
    return _ResolvedBits(bits, first);
  }
}

// ---------------------------------------------------------------------------
// The checks
// ---------------------------------------------------------------------------

class _Checker {
  _Checker({
    required this.graph,
    required this.constraints,
    required this.clocks,
    required this.related,
  });

  final _ClockGraph graph;
  final _ClockConstraints constraints;
  final Map<int, Set<String>> clocks;
  final ClockRelation related;
  final List<ConstraintFinding> findings = <ConstraintFinding>[];

  Set<String> clocksOf(BitRef bit) =>
      bit is NetBit ? clocks[bit.netId] ?? const <String>{} : const {};

  List<ConstraintFinding> run() {
    final complete = constraints.unresolved.isEmpty;

    // The bits on a clock path: backward from every clock pin through logic
    // and the clock primitives, never through a select.
    final coneCells = <Cell>{};
    for (final pin in graph.clockPins) {
      graph.roots(pin.bit, cells: coneCells);
    }

    final fabricMuxes = _fabricMuxes(coneCells);
    final covered = <Cell>{};
    final reportedMuxes = <Cell>{...fabricMuxes};
    if (complete) {
      _primitiveMuxes(coneCells, covered, reportedMuxes);
    }
    _unclockedPins(covered, complete: complete);
    if (complete) _multipleClocks(reportedMuxes);
    if (!complete) {
      final shown = constraints.unresolved.take(3).join('; ');
      final more = constraints.unresolved.length > 3
          ? '; and ${constraints.unresolved.length - 3} more'
          : '';
      final at = constraints.firstUnresolved;
      findings.add(
        ConstraintFinding(
          ruleId: ConstraintRuleIds.clockCoverageIncomplete,
          severity: Severity.note,
          file: at?.$1,
          line: at?.$2.line ?? 1,
          column: at?.$2.column ?? 1,
          message:
              'Clock coverage was checked only for clock multiplexers in '
              'logic and clocks with no driver: LintCrux cannot resolve '
              '$shown$more to objects of the design (a -filter or an '
              '-of_objects query), so it cannot tell which clock reaches '
              'each register.',
          extra: <String, Object?>{'unresolved': constraints.unresolved},
        ),
      );
    }
    return findings;
  }

  /// Multiplexers in logic on a clock path with two or more data inputs
  /// that are not constants.
  Set<Cell> _fabricMuxes(Set<Cell> coneCells) {
    final out = <Cell>{};
    final cells = coneCells.where((c) => _muxTypes.contains(c.type)).toList()
      ..sort((a, b) => a.name.compareTo(b.name));
    for (final cell in cells) {
      final outputs = cell.connections['Y'] ?? const <BitRef>[];
      for (var i = 0; i < outputs.length; i++) {
        final data = <BitRef>{
          for (final (b, select) in graph.feeding(cell, 'Y', i))
            if (!select && b is NetBit) b,
        };
        if (data.length < 2) continue;
        final selects = <BitRef>{
          for (final (b, select) in graph.feeding(cell, 'Y', i))
            if (select) b,
        };
        final inputNames = <String>{
          for (final b in data)
            for (final r in graph.roots(b)) _rootLabel(r),
        }.toList()..sort();
        final selectNames = <String>{
          for (final b in selects)
            for (final r in graph.roots(b)) _rootLabel(r),
        }.toList()..sort();
        final outName = graph.nameOf(outputs[i]);
        final declared = <String>{
          for (final b in data) ...clocksOf(b),
        };
        final missing =
            declared.length >= 2 &&
            !_allRelated(declared) &&
            !constraints.generated.any(
              (g) => clocksOf(outputs[i]).contains(g),
            );
        findings.add(
          ConstraintFinding(
            ruleId: ConstraintRuleIds.clockMuxInFabric,
            severity: Severity.warning,
            message:
                'Clock multiplexer built in logic'
                '${outName == null ? '' : ' drives `$outName`'}: it selects '
                'between ${_list(inputNames)}'
                '${selectNames.isEmpty ? '' : ' on ${_list(selectNames)}'}. '
                'A multiplexer in fabric can glitch when its select changes; '
                'a clock-buffer multiplexer (BUFGMUX, BUFGCTRL) switches '
                'cleanly.'
                '${missing ? ' The constraints also declare no generated '
                          'clock per input and no set_clock_groups between '
                          '${_list(declared.toList()..sort())}.' : ''}',
            declaration: CdcSourceSpan.parse(cell.attributes['src']),
            extra: <String, Object?>{
              'clock_mux': cell.name,
              'mux_inputs': inputNames,
              'mux_select': selectNames,
              'output': ?outName,
            },
          ),
        );
        out.add(cell);
        break;
      }
    }
    return out;
  }

  bool _allRelated(Set<String> names) {
    final list = names.toList();
    for (var i = 0; i < list.length; i++) {
      for (var j = i + 1; j < list.length; j++) {
        if (!related(list[i], list[j])) return false;
      }
    }
    return true;
  }

  /// The clock-buffer multiplexers on a clock path: an input no clock
  /// reaches, or two input clocks with nothing that relates them.
  void _primitiveMuxes(
    Set<Cell> coneCells,
    Set<Cell> covered,
    Set<Cell> reported,
  ) {
    final muxes =
        coneCells
            .where(
              (c) =>
                  kXilinxClockPrimitives[c.type]?.kind ==
                  ClockPrimitiveKind.mux,
            )
            .toList()
          ..sort((a, b) => a.name.compareTo(b.name));
    // A multiplexer with an unclocked input covers what is downstream of it;
    // decided first for every one, so one behind another stops there.
    for (final cell in muxes) {
      final primitive = kXilinxClockPrimitives[cell.type]!;
      for (final pin in primitive.clockInputs) {
        final bit = cell.connections[pin]?.firstOrNull;
        if (bit is NetBit && clocksOf(bit).isEmpty) covered.add(cell);
      }
    }
    for (final cell in muxes) {
      final primitive = kXilinxClockPrimitives[cell.type]!;
      final span = CdcSourceSpan.parse(cell.attributes['src']);
      final inputClocks = <String, Set<String>>{};
      var unclocked = false;
      for (final pin in primitive.clockInputs) {
        final bit = cell.connections[pin]?.firstOrNull;
        if (bit is! NetBit) continue;
        final here = clocksOf(bit);
        if (here.isNotEmpty) {
          inputClocks[pin] = here;
          continue;
        }
        unclocked = true;
        final roots = graph.roots(bit, stopAt: covered.difference({cell}));
        final open = roots.where((r) => r.kind != _RootKind.coveredMux);
        if (open.isEmpty) continue;
        final names = open.map(_rootLabel).toSet().toList()..sort();
        final single = open.length == 1 ? open.single : null;
        findings.add(
          ConstraintFinding(
            ruleId: ConstraintRuleIds.clockMuxUnclockedInput,
            severity: Severity.warning,
            message:
                'Input $pin of ${cell.type} `${_vivado(cell.name)}` takes '
                '${_list(names)}, which no create_clock or '
                'create_generated_clock reaches, so the clocks this '
                'multiplexer selects are not all declared.',
            declaration: span,
            extra: <String, Object?>{
              'clock_mux': _vivado(cell.name),
              'mux_input': pin,
              'sources': names,
              MergeKey.rawKey: ?_mergeKeyFor(single),
            },
          ),
        );
        reported.add(cell);
      }
      if (unclocked) continue;
      final union = <String>{for (final s in inputClocks.values) ...s};
      if (union.length < 2) continue;
      final out = cell.connections[primitive.outputs.first]?.firstOrNull;
      final atOutput = out == null ? const <String>{} : clocksOf(out);
      final generatedHere = atOutput.intersection(constraints.generated);
      final byGenerated =
          generatedHere.length >= inputClocks.length &&
          _allRelated(generatedHere);
      if (byGenerated || _allRelated(union)) continue;
      final names = union.toList()..sort();
      findings.add(
        ConstraintFinding(
          ruleId: ConstraintRuleIds.clockMuxUnconstrained,
          severity: Severity.warning,
          message:
              '${cell.type} `${_vivado(cell.name)}` selects between '
              '${_list(names)} with neither one create_generated_clock per '
              'input on its output (in a set_clock_groups '
              '-physically_exclusive) nor a set_clock_groups or set_false_path '
              'between the input clocks, so a timing tool times paths '
              'between clocks that are never on at the same time.',
          declaration: span,
          extra: <String, Object?>{
            'clock_mux': _vivado(cell.name),
            'clocks': names,
          },
        ),
      );
      reported.add(cell);
    }
  }

  /// Sequential cells no declared clock reaches, one finding per set of
  /// sources; an undriven clock is reported whatever the constraints say.
  void _unclockedPins(Set<Cell> covered, {required bool complete}) {
    final groups = <String, List<_ClockPin>>{};
    final rootsOf = <String, Set<_Root>>{};
    for (final pin in graph.clockPins) {
      if (clocksOf(pin.bit).isNotEmpty) continue;
      final roots = graph.roots(pin.bit, stopAt: covered);
      final open = roots.where((r) => r.kind != _RootKind.coveredMux).toSet();
      if (open.isEmpty) continue;
      final undriven = open.every((r) => r.kind == _RootKind.undriven);
      if (!complete && !undriven) continue;
      final key = (open.map((r) => r.key).toList()..sort()).join('|');
      (groups[key] ??= <_ClockPin>[]).add(pin);
      rootsOf[key] = open;
    }
    final keys = groups.keys.toList()..sort();
    for (final key in keys) {
      final pins = groups[key]!;
      final roots = rootsOf[key]!;
      final spans = <CdcSourceSpan>[
        for (final p in pins)
          if (CdcSourceSpan.parse(p.cell.attributes['src'])
              case final CdcSourceSpan s)
            s,
      ]..sort(_bySpan);
      final undriven = roots.every((r) => r.kind == _RootKind.undriven);
      final names = roots.map(_rootLabel).toSet().toList()..sort();
      final count = pins.length;
      final cells = count == 1 ? '1 register' : '$count registers';
      final single = roots.length == 1 ? roots.single : null;
      final String message;
      if (undriven) {
        message =
            '$cells ${count == 1 ? 'is' : 'are'} clocked by ${_list(names)}, '
            'which nothing drives, so no clock reaches '
            '${count == 1 ? 'it' : 'them'} and '
            '${count == 1 ? 'it never clocks' : 'they never clock'}.';
      } else {
        message =
            'No declared clock reaches $cells: the clock comes from '
            '${_list([for (final r in roots) _rootPhrase(r)]..sort())}. '
            '${_advice(roots)}';
      }
      findings.add(
        ConstraintFinding(
          ruleId: undriven
              ? ConstraintRuleIds.undrivenClock
              : ConstraintRuleIds.noClock,
          severity: undriven ? Severity.error : Severity.warning,
          message: message,
          declaration: spans.firstOrNull,
          extra: <String, Object?>{
            'registers': count,
            'sources': names,
            MergeKey.rawKey: ?_mergeKeyFor(single),
          },
        ),
      );
    }
  }

  /// Clock pins two clocks reach with nothing relating them.
  void _multipleClocks(Set<Cell> reportedMuxes) {
    final groups = <String, List<_ClockPin>>{};
    final pairsOf = <String, List<(String, String)>>{};
    for (final pin in graph.clockPins) {
      final here = clocksOf(pin.bit).toList()..sort();
      if (here.length < 2) continue;
      final pairs = <(String, String)>[
        for (var i = 0; i < here.length; i++)
          for (var j = i + 1; j < here.length; j++)
            if (!related(here[i], here[j])) (here[i], here[j]),
      ];
      if (pairs.isEmpty) continue;
      final passed = <Cell>{};
      graph.roots(pin.bit, cells: passed);
      if (passed.any(reportedMuxes.contains)) continue;
      final key = here.join('|');
      (groups[key] ??= <_ClockPin>[]).add(pin);
      pairsOf[key] = pairs;
    }
    final keys = groups.keys.toList()..sort();
    for (final key in keys) {
      final pins = groups[key]!;
      final names = key.split('|');
      final spans = <CdcSourceSpan>[
        for (final p in pins)
          if (CdcSourceSpan.parse(p.cell.attributes['src'])
              case final CdcSourceSpan s)
            s,
      ]..sort(_bySpan);
      final count = pins.length;
      final pairs = pairsOf[key]!;
      findings.add(
        ConstraintFinding(
          ruleId: ConstraintRuleIds.multipleClocks,
          severity: Severity.warning,
          message:
              '${count == 1 ? '1 register has its' : '$count registers have '
                        'their'} clock pin reached by '
              '${_list([for (final n in names) '`$n`'])}, with no '
              'set_clock_groups or set_false_path (both ways) between '
              '${_list([for (final (a, b) in pairs) '`$a` and `$b`'])}.',
          declaration: spans.firstOrNull,
          extra: <String, Object?>{'registers': count, 'clocks': names},
        ),
      );
    }
  }

  static int _bySpan(CdcSourceSpan a, CdcSourceSpan b) {
    final f = a.file.compareTo(b.file);
    if (f != 0) return f;
    final l = a.line.compareTo(b.line);
    return l != 0 ? l : a.column.compareTo(b.column);
  }

  String _rootLabel(_Root r) => switch (r.kind) {
    _RootKind.blackBox => '`${_vivado(r.cell!.name)}/${r.pin}`',
    _RootKind.constant => 'a constant ${r.name}',
    _RootKind.coveredMux => '`${_vivado(r.name)}`',
    _ => '`${r.name}`',
  };

  String _rootPhrase(_Root r) => switch (r.kind) {
    _RootKind.port => 'port `${r.name}`, which no create_clock declares',
    _RootKind.undriven => '`${r.name}`, which nothing drives',
    _RootKind.constant => 'a constant ${r.name}',
    _RootKind.register => 'the output of register `${r.name}`',
    _RootKind.blackBox =>
      'pin ${r.pin} of `${_vivado(r.cell!.name)}` (${r.cell!.type}), a black '
          'box LintCrux does not see into',
    _RootKind.logic => '`${r.name}`, the output of a ${r.cell!.type} cell',
    _RootKind.coveredMux => '`${_vivado(r.name)}`',
  };

  static String _advice(Set<_Root> roots) {
    if (roots.any((r) => r.kind == _RootKind.register)) {
      return 'A clock divided by a register needs a create_generated_clock '
          'on the register output.';
    }
    if (roots.any((r) => r.kind == _RootKind.blackBox)) {
      return 'A create_clock or create_generated_clock on the black box '
          'output declares it.';
    }
    return 'A create_clock on the source declares it.';
  }

  /// The merge key of a finding about one source, `unconstrained/clock:<net>`,
  /// when that source is a top-level port or net: the key the checkrtl
  /// engine puts on its own finding for the same clock.
  static String? _mergeKeyFor(_Root? root) {
    if (root == null) return null;
    if (root.kind != _RootKind.port && root.kind != _RootKind.undriven) {
      return null;
    }
    final name = root.name;
    if (name.contains('.') || name.contains('/') || name.contains(' ')) {
      return null;
    }
    final key = 'unconstrained/clock:$name';
    return MergeKey.isValid(key) ? key : null;
  }

  static String _list(List<String> items) {
    if (items.isEmpty) return 'nothing';
    final shown = items.take(kMaxListedClockNames).toList();
    final more = items.length - shown.length;
    final tail = more > 0 ? ' and $more more' : '';
    if (shown.length == 1) return '${shown.single}$tail';
    if (more > 0) return '${shown.join(', ')}$tail';
    return '${shown.sublist(0, shown.length - 1).join(', ')} and '
        '${shown.last}';
  }
}
