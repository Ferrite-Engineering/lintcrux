// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_netlist/crux_netlist.dart';

/// The declared names of each net bit in one module, bit by bit.
///
/// A bit of a one-bit net is called by the net's name (`s3`); a bit of a
/// wider net by the name and its position counted from the least significant
/// bit (`sh[3]`), the convention `CdcDomainAnalysis` names stages by. Names
/// Yosys made (a `$` name) are left out. The netlist rules use one of these
/// per netlist, so a name in the design before technology mapping and the
/// same name after it are the same string.
class NetlistBitNames {
  /// Indexes [module].
  NetlistBitNames(Module module) {
    void add(String name, List<BitRef> bits, {required bool port}) {
      if (name.startsWith(r'$')) return;
      for (var i = 0; i < bits.length; i++) {
        final bit = bits[i];
        if (bit is! NetBit) continue;
        final key = bits.length == 1 ? name : '$name[$i]';
        final names = _names[bit.netId] ??= <String>[];
        if (!names.contains(key)) names.add(key);
        if (port) _ports.add(key);
        _bitOf.putIfAbsent(key, () => bit.netId);
      }
    }

    for (final entry in module.ports.entries) {
      add(entry.key, entry.value.bits, port: true);
    }
    for (final entry in module.nets.entries) {
      add(entry.key, entry.value.bits, port: false);
      final src = entry.value.attributes['src'];
      if (src != null) _sources[entry.key] = src;
    }
  }

  final Map<int, List<String>> _names = <int, List<String>>{};
  final Map<String, int> _bitOf = <String, int>{};
  final Set<String> _ports = <String>{};
  final Map<String, String> _sources = <String, String>{};

  /// Every declared name of [bit], ports first.
  List<String> namesOf(int bit) => _names[bit] ?? const <String>[];

  /// The bit called [name], or `null`.
  int? bitNamed(String name) => _bitOf[name];

  /// What a flop driving [bit] is known by: a declared net that is not a
  /// port (`r4`, not the output `q` it drives), a name without a hierarchy
  /// separator first, else a port; `null` when the bit has no declared name.
  String? flopName(int bit) => _best(bit, preferPort: false);

  /// What a reader calls [bit] where it reaches a port: the port's name
  /// first, else the best declared name.
  String? signalName(int bit) => _best(bit, preferPort: true);

  /// The `src` attribute of the net called [netName] (the name without a
  /// bit position), where the RTL declares it, when the reader kept it.
  String? sourceOf(String netName) {
    final bracket = netName.indexOf('[');
    return _sources[bracket < 0 ? netName : netName.substring(0, bracket)];
  }

  String? _best(int bit, {required bool preferPort}) {
    final names = namesOf(bit);
    if (names.isEmpty) return null;
    int rank(String name) {
      final isPort = _ports.contains(name);
      final portRank = preferPort ? (isPort ? 0 : 2) : (isPort ? 2 : 0);
      return portRank + (name.contains('.') ? 1 : 0);
    }

    var best = names.first;
    for (final name in names.skip(1)) {
      if (rank(name) < rank(best)) best = name;
    }
    return best;
  }
}
