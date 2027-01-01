// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/features/auto_reload/providers/auto_reload_controller.dart';
import 'package:lintcrux/features/run/providers/lint_run_notifier.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';

/// Runs auto-reload for the project tab it wraps.
///
/// Watching [autoReloadControllerProvider] from here is what spawns the
/// tab's source watchers: the controller does nothing until something
/// watches it, and it must bind to the tab's own container so it watches
/// that tab's project. (It is deliberately not a per-tab startup hook: the
/// Pro overlay replaces that list wholesale.)
///
/// In prompt mode the controller raises [pendingReloadProvider]; this host
/// answers with an announced snackbar offering **Re-run now**, and clears
/// the flag when the banner is used. The host also closes the banner it
/// raised when the flag clears some other way (a manual run) and when it
/// leaves the tree, and never one another tab's host raised.
class AutoReloadHost extends ConsumerStatefulWidget {
  /// Creates an [AutoReloadHost] around [child].
  const AutoReloadHost({required this.child, super.key});

  /// The tab content.
  final Widget child;

  @override
  ConsumerState<AutoReloadHost> createState() => _AutoReloadHostState();
}

class _AutoReloadHostState extends ConsumerState<AutoReloadHost> {
  /// The messenger the prompt is raised on, kept so [dispose] can close the
  /// banner without a context lookup.
  ScaffoldMessengerState? _messenger;

  /// Whether this host raised the banner that is up now. A banner another
  /// tab's host raised is never ours to close.
  bool _raised = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.maybeOf(context);
  }

  @override
  void dispose() {
    final messenger = _messenger;
    if (_raised && messenger != null && messenger.mounted) {
      _raised = false;
      hideCruxReloadPromptOn(messenger);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    ref
      ..watch(autoReloadControllerProvider)
      ..listen<bool>(pendingReloadProvider, (_, pending) {
        if (pending) {
          _showPrompt();
        } else {
          _hidePrompt();
        }
      })
      // A run the banner did not start (toolbar, menu) reads the sources the
      // change is about, so it settles the pending change: clearing the flag
      // closes the banner, and Re-run cannot start a second run. Re-run's own
      // path clears the flag before it runs.
      ..listen<bool>(lintRunProvider.select((s) => s.isRunning), (was, now) {
        if (now && !(was ?? false) && ref.read(pendingReloadProvider)) {
          ref.read(pendingReloadProvider.notifier).markPending(pending: false);
        }
      });
    return widget.child;
  }

  /// Closes our banner when the pending flag cleared without it being used
  /// (a manual run settled the change).
  void _hidePrompt() {
    if (!_raised) return;
    _raised = false;
    hideCruxReloadPrompt(context);
  }

  /// The suite's source-changed prompt, the same banner in every product. It
  /// stays until the user chooses, and asks once however many changes land
  /// while it is up.
  void _showPrompt() {
    final l10n = L10N.of(context);
    void settle() {
      _raised = false;
      ref.read(pendingReloadProvider.notifier).markPending(pending: false);
    }

    final raised = showCruxReloadPrompt(
      context,
      message: l10n.autoReloadPromptMessage,
      reloadLabel: l10n.autoReloadActionRerun,
      ignoreLabel: l10n.fileWatcherIgnore,
      onReload: () {
        settle();
        final project = ref.read(currentProjectProvider);
        if (project == null) return;
        unawaited(ref.read(lintRunProvider.notifier).runAll(project));
      },
      onIgnore: settle,
    );
    if (raised) _raised = true;
  }
}
