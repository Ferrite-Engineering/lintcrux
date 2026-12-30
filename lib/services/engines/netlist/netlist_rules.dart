// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:meta/meta.dart';

/// Which netlist a rule reads.
///
/// One Yosys run serves every enabled rule: the design is read and elaborated
/// once, and the netlist is written at each stage some rule needs (see
/// `NetlistEngine.yosysPlan`). Elaboration is the expensive part on a large
/// design; the passes after it cost little.
enum NetlistStage {
  /// Straight after `proc`: processes turned into cells, nothing optimized
  /// or flattened. An `init` attribute is still on the wire it was declared
  /// on, which later passes (`opt_dff`, `flatten`) move or drop.
  proc,

  /// After `proc; flatten; opt_expr; opt_clean; opt_dff; opt_clean`: one
  /// module, flip-flops in their final shape, a hold turned into an enable on
  /// the flip-flop's EN pin. For rules about registers, resets and enables.
  /// No `opt_merge`: two equal expressions stay two nets, as written.
  flattened,
}

/// A rule of the `netlist` engine.
@immutable
class NetlistRule {
  const NetlistRule._(this.name, this.stage);

  /// The rule's name after the `netlist/` prefix, as the project config and
  /// the rule database spell it.
  final String name;

  /// The netlist it reads.
  final NetlistStage stage;

  /// The engine-namespaced id findings carry: `netlist/<name>`.
  String get id => '${NetlistRules.engineId}/$name';

  @override
  String toString() => id;
}

/// The netlist engine's rules, and how a project turns them on.
///
/// Every netlist rule is off until the project enables it: under
/// `perEngineOptions.netlist.rules`, a list of rule names, with or without
/// the `netlist/` prefix:
///
/// ```json
/// "perEngineOptions": { "netlist": { "rules": ["initial-value"] } }
/// ```
///
/// With no rule enabled the engine is not run at all (see
/// `EngineCapabilities.runsOnlyWithEnabledRules`).
abstract final class NetlistRules {
  /// The engine id, and the prefix of every rule id.
  static const String engineId = 'netlist';

  /// The per-engine option that lists the enabled rules.
  static const String rulesOption = 'rules';

  /// `netlist/initial-value`: a signal declared or `initial`-assigned with a
  /// start value, which some FPGA synthesis drops.
  static const NetlistRule initialValue = NetlistRule._(
    'initial-value',
    NetlistStage.proc,
  );

  /// `netlist/unreset-control`: a flop with no reset whose value reaches a
  /// control input through combinational logic, unless a flop with a reset
  /// masks it out of reset (lintcrux#58).
  static const NetlistRule unresetControl = NetlistRule._(
    'unreset-control',
    NetlistStage.flattened,
  );

  /// `netlist/strobe-from-logic`: a signal named as a tick, strobe or clock
  /// enable ([strobeNamesOption]) that logic drives, not a flop.
  static const NetlistRule strobeFromLogic = NetlistRule._(
    'strobe-from-logic',
    NetlistStage.flattened,
  );

  /// `netlist/enable-from-logic`: a net that is the enable of at least
  /// [enableFanOutOption] registers and that logic drives, not a flop.
  static const NetlistRule enableFromLogic = NetlistRule._(
    'enable-from-logic',
    NetlistStage.flattened,
  );

  /// Every rule, in the order findings are reported.
  static const List<NetlistRule> all = <NetlistRule>[
    initialValue,
    unresetControl,
    strobeFromLogic,
    enableFromLogic,
  ];

  /// The per-engine option that lists the signal-name patterns of
  /// [strobeFromLogic]; absent means `StrobeNamePatterns.defaults`.
  static const String strobeNamesOption = 'strobeNames';

  /// The per-engine option that holds the fan-out threshold of
  /// [enableFromLogic]; absent means `EnableFromLogicRule.defaultThreshold`.
  static const String enableFanOutOption = 'enableFanOut';

  /// The rule called [name] (`initial-value` or `netlist/initial-value`), or
  /// `null` for a name no rule has.
  static NetlistRule? byName(String name) {
    final bare = name.startsWith('$engineId/')
        ? name.substring(engineId.length + 1)
        : name;
    for (final rule in all) {
      if (rule.name == bare) return rule;
    }
    return null;
  }

  /// The rules [options] (a project's `perEngineOptions.netlist`) enables.
  static NetlistRuleSelection selectionFrom(Map<String, Object?> options) {
    final raw = options[rulesOption];
    if (raw == null) return const NetlistRuleSelection(<NetlistRule>[]);
    if (raw is! List) {
      return NetlistRuleSelection(
        const <NetlistRule>[],
        unknown: <String>[
          '$raw',
        ],
      );
    }
    final enabled = <NetlistRule>[];
    final unknown = <String>[];
    for (final entry in raw) {
      final rule = entry is String ? byName(entry.trim()) : null;
      if (rule == null) {
        unknown.add('$entry');
      } else if (!enabled.contains(rule)) {
        enabled.add(rule);
      }
    }
    // Reported in the order of [all], whatever order the config lists them.
    enabled.sort((a, b) => all.indexOf(a).compareTo(all.indexOf(b)));
    return NetlistRuleSelection(enabled, unknown: unknown);
  }
}

/// The rules a project enabled, and the names it gave that are no rule.
@immutable
class NetlistRuleSelection {
  /// Creates a selection.
  const NetlistRuleSelection(this.enabled, {this.unknown = const <String>[]});

  /// The enabled rules, in [NetlistRules.all] order.
  final List<NetlistRule> enabled;

  /// Entries of the option that name no rule, as written. A misspelled rule
  /// would otherwise be a rule silently not run.
  final List<String> unknown;

  /// The stages the enabled rules read, in pass order.
  List<NetlistStage> get stages => <NetlistStage>[
    for (final stage in NetlistStage.values)
      if (enabled.any((r) => r.stage == stage)) stage,
  ];
}
