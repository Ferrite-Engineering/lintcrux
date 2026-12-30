// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:crux_settings_ui/crux_settings_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/engines/netlist/netlist_rules.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:lintcrux/services/project/project_file_codec.dart';

/// One switch per rule that is off by default (the netlist engine's), each
/// saved in the open project's `.lintcrux` file under
/// `perEngineOptions.netlist.rules`.
///
/// The same line a user can write by hand: the switch is the project file,
/// so CI and the rest of the team run what this shows. Without an open
/// project the switches are shown off and disabled, with a line saying why.
class ProjectRuleToggles extends ConsumerWidget {
  /// Creates the list.
  const ProjectRuleToggles({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10N.of(context);
    final project = ref.watch(currentProjectProvider);
    final options =
        project?.perEngineOptions[NetlistRules.engineId] ??
        const <String, Object?>{};
    final enabled = NetlistRules.selectionFrom(options).enabled;
    final textTheme = Theme.of(context).textTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          l10n.engineConfigProjectRulesHeader,
          style: textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        Text(
          project == null
              ? l10n.engineConfigProjectRulesNoProject
              : l10n.engineConfigProjectRulesHelp,
          style: textTheme.bodySmall,
        ),
        const SizedBox(height: 8),
        for (final rule in NetlistRules.all)
          CruxFormRow.toggle(
            key: ValueKey('projectRule-${rule.id}'),
            label: rule.id,
            help: _helpFor(l10n, rule),
            value: enabled.contains(rule),
            onChanged: project == null
                ? null
                : (on) => unawaited(_save(context, ref, rule, on)),
          ),
      ],
    );
  }

  static String _helpFor(L10N l10n, NetlistRule rule) => switch (rule.name) {
    'initial-value' => l10n.engineConfigRuleInitialValueHelp,
    'unreset-control' => l10n.engineConfigRuleUnresetControlHelp,
    _ => '',
  };
}

Future<void> _save(
  BuildContext context,
  WidgetRef ref,
  NetlistRule rule,
  bool enabled,
) async {
  try {
    await ref
        .read(currentProjectProvider.notifier)
        .saveEnabledRule(NetlistRules.engineId, rule.name, enabled);
  } on ProjectFileException catch (e) {
    if (!context.mounted) return;
    showCruxErrorSnack(context, e.message);
  }
}
