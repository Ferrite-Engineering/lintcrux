// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:lintcrux/services/engines/netlist/initial_value_rule.dart';

/// The merge key a Verilator finding carries, or `null`.
///
/// Today one rule has one: `PROCASSINIT` (a process assigns a variable that
/// was declared with an initial value) is the same finding as the netlist
/// engine's `netlist/initial-value` on that signal, so both carry
/// `init/signal:<instance>.<signal>` and a run with both engines shows it
/// once (see `FindingMerge`).
///
/// [text] is everything Verilator printed for the finding: the headline
/// names the signal (`... with initial value: 'cnt'`) and a note names the
/// instance (`In instance 'top.u_rx'`; older releases leave the quotes
/// off). The instance path starts at the top module, which is how the
/// netlist engine names a module it can place on exactly one path
/// (`InitialValueReader`). A finding that names neither gets no key and is
/// shown unmerged.
String? verilatorMergeKey({required String rule, required String text}) {
  if (rule != 'PROCASSINIT') return null;
  final signal = _initialValueSignal.firstMatch(text)?.group(1);
  final instance = _instance.firstMatch(text)?.group(1);
  if (signal == null || instance == null) return null;
  return InitialValueRule.mergeKeyFor(instance, signal);
}

final RegExp _initialValueSignal = RegExp(r"initial value: '([^'\s]+)'");

final RegExp _instance = RegExp(r"In instance '?([^'\s]+)'?");
