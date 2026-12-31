// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_keybindings/crux_keybindings.dart'
    show formatShortcutLabel;
import 'package:crux_material/crux_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/core/shortcuts/lintcrux_action.dart';
import 'package:lintcrux/core/shortcuts/lintcrux_action_descriptors.dart';
import 'package:lintcrux/core/shortcuts/shortcut_bindings_provider.dart';
import 'package:lintcrux/features/workspace/providers/lintcrux_action_context_provider.dart';
import 'package:lintcrux/features/workspace/providers/workspace_provider.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';

/// Key of the split button in a pane's tab bar. The same key WaveCrux and
/// NetCrux give theirs, so a cross-product test finds it the same way.
const Key kTabBarSplitPaneRightButtonKey = ValueKey<String>(
  'tabBarSplitPaneRightButton',
);

/// What follows the tab chips of every pane's tab bar, supplied through
/// `PaneHost.paneTrailingActionsBuilder`: the Split Pane Right button.
///
/// The button is the tab bar's face of the Split Pane Right action, the one
/// the menu, the command palette and `Ctrl/Cmd+\` offer: the same label, the
/// user's live binding in the tooltip, the same enablement (the descriptor
/// table's `splitPaneRight` gate, which is `Workspace.canSplitPaneRight`: one
/// pane and at least two tabs in it, so no pane is ever left empty), and the
/// same `LintcruxWorkspaceNotifier.splitPaneRight`, which moves the active tab
/// into the new pane and emits the one `pane.split` event. It is absent rather
/// than disabled when the gate is shut, as in WaveCrux, so a split
/// workspace's panes carry no dead control.
///
/// It reads only root-scoped state (the workspace, the action context and the
/// bindings), never a tab's providers: the tab bar sits in the pane's scope,
/// outside every tab's `UncontrolledProviderScope`, so the button needs no tab
/// container and cannot mount one a second time.
class PaneTrailingActions extends ConsumerWidget {
  /// Creates the trailing actions.
  const PaneTrailingActions({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final canSplit = ref.watch(
      lintcruxActionContextProvider.select(
        (ctx) => isActionEnabled(LintcruxAction.splitPaneRight, ctx),
      ),
    );
    if (!canSplit) return const SizedBox.shrink();
    final label = L10N.of(context).actionSplitPaneRight;
    final shortcut = formatShortcutLabel(
      ref.watch(shortcutBindingsProvider)[LintcruxAction.splitPaneRight],
    );
    return CruxIconButton(
      key: kTabBarSplitPaneRightButtonKey,
      icon: const Icon(Icons.vertical_split),
      iconSize: 16,
      tooltip: shortcut.isEmpty ? label : '$label  ($shortcut)',
      onPressed: () =>
          unawaited(ref.read(workspaceProvider.notifier).splitPaneRight()),
    );
  }
}
