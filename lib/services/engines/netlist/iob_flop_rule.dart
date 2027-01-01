// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';
import 'package:lintcrux/services/engines/cdc/cdc_domain_analysis.dart';
import 'package:lintcrux/services/engines/cdc/cdc_source_span.dart';
import 'package:lintcrux/services/engines/netlist/netlist_bit_names.dart';
import 'package:meta/meta.dart';

// The `netlist/iob-flop` rule (lintcrux#63), over the netlist Yosys writes
// after `proc; flatten; opt_dff; opt_clean`, with any primitive the sources
// do not define kept as a black-box cell of its own type.
//
// A flop the place-and-route tool can put in the I/O tile (Xilinx ILOGIC or
// OLOGIC, `IOB = "TRUE"`) takes the pin with nothing in between: the input
// pin drives its D, or its Q drives the output pin and nothing else. Then the
// pin's timing is the I/O tile's and does not move with placement. So, per
// bit of each top-level port:
//
// * an input that drives a flop's D directly, and the flop has no enable or
//   synchronous reset in front of D, is fine. One that reaches a flop only
//   through such a multiplexer, or only through other logic, is a finding.
//   An input that drives only flop clock, enable or reset pins (a control
//   input) is not a data input and is not checked;
// * an output driven by a flop's Q is fine when that Q drives nothing else:
//   no other cell and no other output bit. Driven by logic, or straight by an
//   input, it is a finding.
//
// Exempt: a constant or unused bit, a clock (a bit that reaches a flop's or
// memory's clock pin, directly or through logic), and any bit connected to
// a cell in [IoPrimitives.xilinx]. A vendor flop instantiated by hand
// ([FlopPrimitives.xilinx], `FDRE` and its kin) is a flop like Yosys's own:
// its `D` and `Q` are data, its clock, enable and resets are not, and it has
// an enable or synchronous reset in front of D unless that pin is tied
// inactive. Any other black box is not a flop: an input that reaches one
// reaches something other than a flop's D, and an output with no other
// driver is taken to be driven by it. An `inout` port is not checked.
//
// An enable or synchronous reset is a multiplexer in front of D wherever the
// netlist shows it: folded into the flop by `opt_dff` (`$dffe`, `$sdff`, ...)
// or still a `$mux` whose other input is the flop's own Q or a constant,
// which is how the yosys-slang frontend's netlist of the same RTL looks.
// lintcrux#63's table counts an input through an enable as a finding.

/// Vendor primitives whose pins are exempt from `netlist/iob-flop`.
abstract final class IoPrimitives {
  /// The one table: AMD Xilinx 7-series, UltraScale and UltraScale+ (and
  /// the Spartan-6 DDR registers) I/O buffers (`IBUF*`, `OBUF*`, `IOBUF*`),
  /// DDR registers (`IDDR*`, `ODDR*`), serializers and delays (`ISERDES*`,
  /// `OSERDES*`, `IDELAY*`, `ODELAY*`), global and regional clock buffers
  /// and clock generators (`BUF*`, `MMCM*`, `PLL*`), the configuration
  /// access primitive `STARTUPE2` / `STARTUPE3`, and the pad pull and keeper
  /// cells. A pin wired to one of these is the primitive's business, not a
  /// fabric flop's. Matched on the cell type exactly as instantiated.
  static const Set<String> xilinx = <String>{
    // Input, output and bidirectional buffers.
    'IBUF', 'IBUFG', 'IBUFDS', 'IBUFGDS', 'IBUFDS_DIFF_OUT', //
    'IBUF_IBUFDISABLE', 'IBUF_INTERMDISABLE', 'IBUFDS_IBUFDISABLE',
    'IBUFDS_INTERMDISABLE', 'IBUFE3', 'IBUFDSE3', 'IBUFDS_GTE2',
    'IBUFDS_GTE3', 'IBUFDS_GTE4', 'OBUF', 'OBUFT', 'OBUFDS', 'OBUFTDS',
    'IOBUF', 'IOBUFDS', 'IOBUF_DCIEN', 'IOBUF_INTERMDISABLE',
    'IOBUFDS_DIFF_OUT', 'IOBUFE3', 'IOBUFDSE3',
    // DDR registers.
    'IDDR', 'IDDR_2CLK', 'IDDRE1', 'IDDR2', 'ODDR', 'ODDRE1', 'ODDR2',
    // Serializers and delays.
    'ISERDESE2', 'ISERDESE3', 'OSERDESE2', 'OSERDESE3', 'IDELAYE2',
    'IDELAYE3', 'ODELAYE2', 'ODELAYE3',
    // Clock buffers and generators.
    'BUFG', 'BUFGCE', 'BUFGCE_DIV', 'BUFGCTRL', 'BUFGMUX', 'BUFG_GT',
    'BUFH', 'BUFHCE', 'BUFIO', 'BUFMR', 'BUFR', 'MMCME2_ADV',
    'MMCME2_BASE', 'MMCME3_ADV', 'MMCME3_BASE', 'MMCME4_ADV',
    'MMCME4_BASE', 'PLLE2_ADV', 'PLLE2_BASE', 'PLLE3_ADV', 'PLLE3_BASE',
    'PLLE4_ADV', 'PLLE4_BASE',
    // Configuration access, pad pulls.
    'STARTUPE2', 'STARTUPE3', 'PULLUP', 'PULLDOWN', 'KEEPER',
  };
}

/// The pins of one vendor flop primitive, by role. Every one has a data
/// input `D` and an output `Q`.
@immutable
class FlopPrimitivePins {
  /// Creates the pin table of one primitive.
  const FlopPrimitivePins({
    this.clock = 'C',
    this.enable = 'CE',
    this.syncReset,
    this.asyncReset,
  });

  /// The clock pin.
  final String clock;

  /// The clock enable.
  final String enable;

  /// The synchronous set or reset, a multiplexer in front of D.
  final String? syncReset;

  /// The asynchronous clear or preset, which puts nothing in front of D.
  final String? asyncReset;
}

/// Vendor flop primitives a design instantiates by hand, which
/// `netlist/iob-flop` reads as flops rather than as black boxes.
abstract final class FlopPrimitives {
  /// The one table: the AMD Xilinx fabric flops of 7-series, UltraScale and
  /// UltraScale+ (`FDRE`, `FDSE`, `FDCE`, `FDPE` and their falling-edge
  /// `_1` forms), what a design instantiates to put a register in the I/O
  /// tile with `IOB = "TRUE"`. Latches (`LDCE`, `LDPE`) are not flops and
  /// stay black boxes. Matched on the cell type exactly as instantiated.
  static const Map<String, FlopPrimitivePins> xilinx =
      <String, FlopPrimitivePins>{
        'FDRE': FlopPrimitivePins(syncReset: 'R'),
        'FDRE_1': FlopPrimitivePins(syncReset: 'R'),
        'FDSE': FlopPrimitivePins(syncReset: 'S'),
        'FDSE_1': FlopPrimitivePins(syncReset: 'S'),
        'FDCE': FlopPrimitivePins(asyncReset: 'CLR'),
        'FDCE_1': FlopPrimitivePins(asyncReset: 'CLR'),
        'FDPE': FlopPrimitivePins(asyncReset: 'PRE'),
        'FDPE_1': FlopPrimitivePins(asyncReset: 'PRE'),
      };
}

/// Black-box declarations of the [FlopPrimitives.xilinx] flops, as Verilog
/// for `read_verilog -lib`, for a yosys-slang read of a design that
/// instantiates them by hand without defining them.
///
/// The Yosys-shipped library `+/xilinx/cells_xtra.v` does not define these
/// flops: `cells_sim.v` defines them with their behaviour (a `lib_whitebox`,
/// whose processes the `write_json` backend refuses). Each declares the
/// flop's `Q`, `C`, `CE`, `D` and its set or reset pin from
/// [FlopPrimitivePins], and `INIT` (`1'b1` for the set and preset forms, as
/// in `cells_sim.v`) plus the `IS_<pin>_INVERTED` parameters the Xilinx
/// library has (the `_1` falling-edge forms have `INIT` only), so an instance
/// that sets any of them elaborates.
String xilinxFlopBlackBoxes() {
  final out = StringBuffer();
  FlopPrimitives.xilinx.forEach((name, pins) {
    final control = pins.syncReset ?? pins.asyncReset!;
    final init = (control == 'S' || control == 'PRE') ? "1'b1" : "1'b0";
    out
      ..writeln('(* blackbox *)')
      ..writeln(
        'module $name(output Q, input ${pins.clock}, input ${pins.enable}, '
        'input D, input $control);',
      )
      ..writeln('  parameter [0:0] INIT = $init;');
    if (!name.endsWith('_1')) {
      for (final pin in <String>[pins.clock, 'D', control]) {
        out.writeln("  parameter [0:0] IS_${pin}_INVERTED = 1'b0;");
      }
    }
    out.writeln('endmodule');
  });
  return out.toString();
}

/// Black-box declarations of the eight [IoPrimitives.xilinx] buffers that
/// `+/xilinx/cells_xtra.v` does not define (`IBUF`, `IBUFG`, `OBUF`, `OBUFT`,
/// `IOBUF`, `BUFG`, `BUFGCTRL`, `BUFHCE`; Yosys ships them in `cells_sim.v`
/// with behaviour, and `write_json` refuses a whitebox's processes). Ports
/// and parameters follow `cells_sim.v`; the others of [IoPrimitives.xilinx]
/// come from `cells_xtra.v`.
const String xilinxIoBlackBoxes = '''
(* blackbox *)
module IBUF(output O, input I);
  parameter CCIO_EN = "TRUE";
  parameter CAPACITANCE = "DONT_CARE";
  parameter IBUF_DELAY_VALUE = "0";
  parameter IBUF_LOW_PWR = "TRUE";
  parameter IFD_DELAY_VALUE = "AUTO";
  parameter IOSTANDARD = "DEFAULT";
endmodule
(* blackbox *)
module IBUFG(output O, input I);
  parameter CAPACITANCE = "DONT_CARE";
  parameter IBUF_DELAY_VALUE = "0";
  parameter IBUF_LOW_PWR = "TRUE";
  parameter IOSTANDARD = "DEFAULT";
endmodule
(* blackbox *)
module OBUF(output O, input I);
  parameter CAPACITANCE = "DONT_CARE";
  parameter IOSTANDARD = "DEFAULT";
  parameter DRIVE = 12;
  parameter SLEW = "SLOW";
endmodule
(* blackbox *)
module OBUFT(output O, input I, input T);
  parameter CAPACITANCE = "DONT_CARE";
  parameter integer DRIVE = 12;
  parameter IOSTANDARD = "DEFAULT";
  parameter SLEW = "SLOW";
endmodule
(* blackbox *)
module IOBUF(inout IO, output O, input I, input T);
  parameter integer DRIVE = 12;
  parameter IBUF_LOW_PWR = "TRUE";
  parameter IOSTANDARD = "DEFAULT";
  parameter SLEW = "SLOW";
endmodule
(* blackbox *)
module BUFG(output O, input I);
endmodule
(* blackbox *)
module BUFGCTRL(output O, input I0, input I1, input S0, input S1,
    input CE0, input CE1, input IGNORE0, input IGNORE1);
  parameter [0:0] INIT_OUT = 1'b0;
  parameter PRESELECT_I0 = "FALSE";
  parameter PRESELECT_I1 = "FALSE";
  parameter [0:0] IS_CE0_INVERTED = 1'b0;
  parameter [0:0] IS_CE1_INVERTED = 1'b0;
  parameter [0:0] IS_S0_INVERTED = 1'b0;
  parameter [0:0] IS_S1_INVERTED = 1'b0;
  parameter [0:0] IS_IGNORE0_INVERTED = 1'b0;
  parameter [0:0] IS_IGNORE1_INVERTED = 1'b0;
endmodule
(* blackbox *)
module BUFHCE(output O, input I, input CE);
  parameter [0:0] INIT_OUT = 1'b0;
  parameter CE_TYPE = "SYNC";
  parameter [0:0] IS_CE_INVERTED = 1'b0;
endmodule
''';

/// Every black box the netlist engine adds to a yosys-slang read of a design
/// that instantiates vendor primitives by hand: [xilinxIoBlackBoxes] and
/// [xilinxFlopBlackBoxes], the part `+/xilinx/cells_xtra.v` lacks.
String xilinxPrimitiveBlackBoxes() =>
    xilinxIoBlackBoxes + xilinxFlopBlackBoxes();

/// Why a pin is not an I/O flop's.
enum IobFlopReason {
  /// An input reaches its flop through the flop's enable or synchronous
  /// reset multiplexer.
  inputThroughEnable,

  /// An input reaches no flop's D directly: logic comes first.
  inputThroughLogic,

  /// An output is driven by logic, not by a flop's Q.
  outputFromLogic,

  /// An output is driven straight by an input, with no flop at all.
  outputFromInput,

  /// An output's flop also drives other logic or another output.
  outputFlopShared,
}

/// One `netlist/iob-flop` finding: one port and one reason, for the bits of
/// the port that share it.
@immutable
class IobFlopFinding {
  /// Creates the finding.
  const IobFlopFinding({
    required this.port,
    required this.direction,
    required this.reason,
    required this.bits,
    required this.width,
    this.flop,
    this.alsoDrives = const <String>[],
    this.span,
  });

  /// The top-level port.
  final String port;

  /// `input` or `output`.
  final String direction;

  /// Why.
  final IobFlopReason reason;

  /// The positions of the port's bits the finding is about, least
  /// significant first.
  final List<int> bits;

  /// The port's width.
  final int width;

  /// The flop involved: the one the input reaches through its enable, or
  /// the one driving the output.
  final String? flop;

  /// For [IobFlopReason.outputFlopShared]: what else the flop drives; for
  /// [IobFlopReason.outputFromInput]: the input.
  final List<String> alsoDrives;

  /// Where the port is declared.
  final CdcSourceSpan? span;

  /// The port, with the bit positions when the finding is not about all of
  /// it: `data`, `data[3]`, `data[1,0]`.
  String get subject {
    if (bits.length == width || width == 1) return port;
    return '$port[${bits.reversed.join(',')}]';
  }
}

/// The `netlist/iob-flop` rule.
abstract final class IobFlopRule {
  /// Pins of a flop that are not its data: the clock and the asynchronous
  /// and synchronous controls Yosys's flop cells carry.
  static const Set<String> flopControlPins = <String>{
    'CLK',
    'EN',
    'SRST',
    'ARST',
    'ALOAD',
    'AD',
    'SET',
    'CLR',
  };

  /// Clock pins of Yosys's memory cells.
  static const Set<String> memoryClockPins = <String>{
    'CLK',
    'RD_CLK',
    'WR_CLK',
  };

  /// Output pins of Yosys's internal (`$`) cells. Every other pin of one is
  /// an input.
  static const Set<String> internalOutputPins = <String>{
    'Y',
    'Q',
    'X',
    'CO',
    'RD_DATA',
  };

  /// How many enable and reset multiplexers in front of one flop bit are
  /// seen through, as `CdcDomainAnalysis` bounds the same walk.
  static const int maxControlMuxes = 16;

  /// How many net bits the forward walk from an input looking for a clock
  /// pin visits.
  static const int maxClockWalkBits = 4096;

  /// The findings for [module], the flattened top module.
  ///
  /// [ioPrimitives], [flopPrimitives], [seeThroughEnables],
  /// [checkSharedFlop] and [exemptClocks] exist for the mutation proof only;
  /// every caller leaves them at their defaults.
  static List<IobFlopFinding> findings(
    Module module, {
    @visibleForTesting Set<String> ioPrimitives = IoPrimitives.xilinx,
    @visibleForTesting
    Map<String, FlopPrimitivePins> flopPrimitives = FlopPrimitives.xilinx,
    @visibleForTesting bool seeThroughEnables = true,
    @visibleForTesting bool checkSharedFlop = true,
    @visibleForTesting bool exemptClocks = true,
  }) {
    final m = CdcDomainAnalysis.withoutBuffers(module);
    final names = NetlistBitNames(m);
    bool isFlop(Cell cell) =>
        CdcDomainAnalysis.isRegister(cell.type) ||
        flopPrimitives.containsKey(cell.type);

    // Who drives each bit, who reads it, and which bits touch a primitive.
    final driverOf = <int, (String, String, int)>{};
    final readersOf = <int, List<(String, String, int)>>{};
    final primitiveBits = <int>{};
    // Bit -> the other black boxes (types) it is wired to.
    final boxesOf = <int, Set<String>>{};
    final clockPinBits = <int>{};
    for (final MapEntry(key: name, value: cell) in m.cells.entries) {
      final internal = cell.type.startsWith(r'$');
      final register = CdcDomainAnalysis.isRegister(cell.type);
      final memory = cell.type.startsWith(r'$mem');
      final vendorFlop = flopPrimitives[cell.type];
      for (final MapEntry(key: pin, value: refs) in cell.connections.entries) {
        for (var i = 0; i < refs.length; i++) {
          final ref = refs[i];
          if (ref is! NetBit) continue;
          final bit = ref.netId;
          if (!internal) {
            if (ioPrimitives.contains(cell.type)) {
              primitiveBits.add(bit);
            } else if (vendorFlop != null) {
              if (pin == 'Q') {
                driverOf[bit] = (name, pin, i);
              } else {
                if (pin == vendorFlop.clock) clockPinBits.add(bit);
                (readersOf[bit] ??= <(String, String, int)>[]).add((
                  name,
                  pin,
                  i,
                ));
              }
            } else {
              (boxesOf[bit] ??= <String>{}).add(cell.type);
            }
            continue;
          }
          if ((register && pin == 'CLK') ||
              (memory && memoryClockPins.contains(pin))) {
            clockPinBits.add(bit);
          }
          if (internalOutputPins.contains(pin)) {
            driverOf[bit] = (name, pin, i);
          } else {
            (readersOf[bit] ??= <(String, String, int)>[]).add((name, pin, i));
          }
        }
      }
    }

    // Each flop's enable and reset multiplexers, seen through.
    final flops = <String, Cell>{
      for (final MapEntry(key: name, value: cell) in m.cells.entries)
        if (isFlop(cell)) name: cell,
    };
    // Flop -> the enable and reset multiplexers in front of its D.
    final holdMuxes = <String, Set<String>>{};
    // Flop -> position -> the bit its D takes once those are seen through.
    final dataInputs = <String, List<int?>>{};
    final gated = <String>{};
    for (final MapEntry(key: name, value: cell) in flops.entries) {
      final gatedHere = switch (flopPrimitives[cell.type]) {
        final FlopPrimitivePins pins => _vendorFlopGated(cell, pins),
        null =>
          cell.connections.containsKey('EN') ||
              cell.connections.containsKey('SRST'),
      };
      if (gatedHere) gated.add(name);
      final d = cell.connections['D'] ?? const <BitRef>[];
      final q = cell.connections['Q'] ?? const <BitRef>[];
      final inputs = List<int?>.filled(d.length, null);
      for (var k = 0; k < d.length; k++) {
        var current = d[k];
        var reader = name;
        for (
          var depth = 0;
          seeThroughEnables && depth < maxControlMuxes;
          depth++
        ) {
          if (current is! NetBit) break;
          final driver = driverOf[current.netId];
          if (driver == null) break;
          final (muxName, pin, i) = driver;
          final mux = m.cells[muxName]!;
          if (mux.type != r'$mux' || pin != 'Y') break;
          final readers = readersOf[current.netId] ?? const [];
          if (readers.length != 1 || readers.single.$1 != reader) break;
          final a = mux.connections['A'];
          final b = mux.connections['B'];
          if (a == null || b == null || i >= a.length || i >= b.length) break;
          final own = k < q.length ? q[k] : null;
          bool holds(BitRef ref) =>
              ref is! NetBit || (own is NetBit && ref.netId == own.netId);
          final BitRef next;
          if (holds(a[i])) {
            next = b[i];
          } else if (holds(b[i])) {
            next = a[i];
          } else {
            break;
          }
          (holdMuxes[name] ??= <String>{}).add(muxName);
          gated.add(name);
          reader = muxName;
          current = next;
        }
        inputs[k] = current is NetBit ? current.netId : null;
      }
      dataInputs[name] = inputs;
    }
    // Every multiplexer seen through, for any flop.
    final seenThrough = <String>{for (final s in holdMuxes.values) ...s};

    // Bits that reach a clock pin, directly or through logic.
    bool reachesClock(int start) {
      if (clockPinBits.contains(start)) return true;
      final seen = <int>{start};
      final queue = <int>[start];
      while (queue.isNotEmpty && seen.length < maxClockWalkBits) {
        final bit = queue.removeLast();
        for (final (cellName, _, _) in readersOf[bit] ?? const []) {
          final cell = m.cells[cellName]!;
          if (isFlop(cell)) continue;
          for (final MapEntry(key: pin, value: refs)
              in cell.connections.entries) {
            if (!internalOutputPins.contains(pin)) continue;
            for (final ref in refs) {
              if (ref is! NetBit || !seen.add(ref.netId)) continue;
              if (clockPinBits.contains(ref.netId)) return true;
              queue.add(ref.netId);
            }
          }
        }
      }
      return false;
    }

    final portOccurrences = <int, int>{};
    for (final port in m.ports.values) {
      if (port.direction != PortDirection.output) continue;
      for (final ref in port.bits) {
        if (ref is NetBit) {
          portOccurrences[ref.netId] = (portOccurrences[ref.netId] ?? 0) + 1;
        }
      }
    }
    final inputBits = <int, String>{
      for (final port in m.ports.values)
        if (port.direction == PortDirection.input)
          for (final ref in port.bits)
            if (ref is NetBit) ref.netId: port.name,
    };

    final out = <IobFlopFinding>[];
    for (final port in m.ports.values) {
      if (port.direction == PortDirection.inout) continue;
      final input = port.direction == PortDirection.input;
      // Reason -> bit positions, and the flop or names that go with it.
      final byReason = <IobFlopReason, List<int>>{};
      final flopFor = <IobFlopReason, String>{};
      final drivesFor = <IobFlopReason, Set<String>>{};
      for (var i = 0; i < port.bits.length; i++) {
        final ref = port.bits[i];
        if (ref is! NetBit) continue;
        final bit = ref.netId;
        if (primitiveBits.contains(bit)) continue;
        final boxes = boxesOf[bit] ?? const <String>{};
        IobFlopReason? reason;
        if (input) {
          if (exemptClocks && reachesClock(bit)) continue;
          final readers = readersOf[bit] ?? const [];
          if (readers.isEmpty && boxes.isEmpty) continue;
          var plain = false;
          String? enabledFlop;
          // A black box is not a flop.
          var logic = boxes.isNotEmpty;
          for (final (cellName, pin, _) in readers) {
            final cell = m.cells[cellName]!;
            if (isFlop(cell)) {
              if (pin == 'D') {
                if (gated.contains(cellName)) {
                  enabledFlop ??= cellName;
                } else {
                  plain = true;
                }
              }
              // A control pin: not data.
              continue;
            }
            if (seenThrough.contains(cellName)) {
              if (pin == 'S') continue;
              // A data input of an enable or reset multiplexer: the flop
              // whose data it is.
              for (final MapEntry(key: flop, value: inputs)
                  in dataInputs.entries) {
                if (inputs.contains(bit) &&
                    (holdMuxes[flop]?.contains(cellName) ?? false)) {
                  enabledFlop ??= flop;
                }
              }
              if (enabledFlop == null) logic = true;
              continue;
            }
            logic = true;
          }
          if (plain) continue;
          if (enabledFlop != null) {
            reason = IobFlopReason.inputThroughEnable;
            flopFor[reason] ??= _flopLabel(
              flops[enabledFlop]!,
              names,
              enabledFlop,
            );
          } else if (logic) {
            reason = IobFlopReason.inputThroughLogic;
          } else {
            continue;
          }
        } else {
          if (inputBits[bit] case final String from) {
            reason = IobFlopReason.outputFromInput;
            (drivesFor[reason] ??= <String>{}).add(from);
          } else {
            final driver = driverOf[bit];
            if (driver == null) {
              // Nothing inside drives it: a black box wired to it does.
              if (boxes.isEmpty) continue;
              reason = IobFlopReason.outputFromLogic;
              (byReason[reason] ??= <int>[]).add(i);
              continue;
            }
            final (cellName, pin, _) = driver;
            final cell = m.cells[cellName]!;
            if (!isFlop(cell) || pin != 'Q') {
              reason = IobFlopReason.outputFromLogic;
            } else {
              final own = holdMuxes[cellName] ?? const <String>{};
              final others = <String>{...boxes};
              for (final (reader, _, _) in readersOf[bit] ?? const []) {
                if (own.contains(reader)) continue;
                others.add(_readerLabel(m.cells[reader]!, names));
              }
              if ((portOccurrences[bit] ?? 0) > 1) {
                for (final other in m.ports.values) {
                  if (other.direction != PortDirection.output) continue;
                  if (identical(other, port)) continue;
                  if (other.bits.any((b) => b is NetBit && b.netId == bit)) {
                    others.add(other.name);
                  }
                }
                if (others.isEmpty) others.add(port.name);
              }
              if (!checkSharedFlop || others.isEmpty) continue;
              reason = IobFlopReason.outputFlopShared;
              flopFor[reason] ??= _flopLabel(cell, names, cellName);
              (drivesFor[reason] ??= <String>{}).addAll(others);
            }
          }
        }
        (byReason[reason] ??= <int>[]).add(i);
      }
      for (final MapEntry(key: reason, value: bits) in byReason.entries) {
        out.add(
          IobFlopFinding(
            port: port.name,
            direction: input ? 'input' : 'output',
            reason: reason,
            bits: List<int>.unmodifiable(bits),
            width: port.bits.length,
            flop: flopFor[reason],
            alsoDrives: List<String>.unmodifiable(
              (drivesFor[reason] ?? const <String>{}).toList()..sort(),
            ),
            span: CdcSourceSpan.parse(names.sourceOf(port.name)),
          ),
        );
      }
    }
    return out;
  }

  /// Whether a vendor flop has an enable or synchronous reset in front of
  /// D: its enable is not tied active, or its synchronous reset is not tied
  /// inactive, honouring the primitive's `IS_<pin>_INVERTED` parameter. An
  /// unconnected enable or reset is not taken as tied: what a tool does
  /// with it is the tool's business, so it counts as gated.
  static bool _vendorFlopGated(Cell cell, FlopPrimitivePins pins) {
    bool tiedTo(String pin, {required bool active}) {
      final refs = cell.connections[pin];
      if (refs == null || refs.isEmpty) return false;
      final ref = refs.first;
      if (ref is! ConstantBit) return false;
      final inverted = _parameterSet(cell.parameters['IS_${pin}_INVERTED']);
      final level = switch (ref.value) {
        ConstantBitValue.one => true,
        ConstantBitValue.zero => false,
        ConstantBitValue.x || ConstantBitValue.z => null,
      };
      if (level == null) return false;
      return (level != inverted) == active;
    }

    if (!tiedTo(pins.enable, active: true)) return true;
    if (pins.syncReset case final String reset
        when !tiedTo(reset, active: false)) {
      return true;
    }
    return false;
  }

  /// Whether a parameter Yosys wrote (`1`, a binary string, or an integer)
  /// is non-zero; `false` when it is absent.
  static bool _parameterSet(String? value) {
    if (value == null) return false;
    final v = value.trim();
    if (RegExp(r'^[01]+$').hasMatch(v)) return v.contains('1');
    final n = int.tryParse(v);
    return n != null && n != 0;
  }

  /// A flop's name: the declared net its first `Q` bit drives, else the
  /// cell's own name.
  static String _flopLabel(Cell cell, NetlistBitNames names, String cellName) {
    final q = cell.connections['Q'] ?? const <BitRef>[];
    for (final ref in q) {
      if (ref is! NetBit) continue;
      final name = names.flopName(ref.netId);
      if (name != null) return name;
    }
    return cellName;
  }

  /// What a reader cell is called in a finding: the declared name of the
  /// first output bit it drives, else its type (`$xor`).
  static String _readerLabel(Cell cell, NetlistBitNames names) {
    for (final MapEntry(key: pin, value: refs) in cell.connections.entries) {
      if (!internalOutputPins.contains(pin)) continue;
      for (final ref in refs) {
        if (ref is! NetBit) continue;
        final name = names.signalName(ref.netId);
        if (name != null) return name;
      }
    }
    return cell.type;
  }
}
