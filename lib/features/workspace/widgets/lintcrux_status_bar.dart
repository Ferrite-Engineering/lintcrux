// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:crux_material/crux_material.dart';
import 'package:crux_status_bar/crux_status_bar.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/domain/enums/severity.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/features/run/providers/lint_run_notifier.dart';
import 'package:lintcrux/features/violations/providers/violation_table_provider.dart';
import 'package:lintcrux/features/violations/providers/waived_violation_count_provider.dart';
import 'package:lintcrux/features/workspace/widgets/lintcrux_edu_status_chip.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/plugins/status_bar_trailing_widgets_provider.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:path/path.dart' as p;

/// A tab's **status bar**, on the shared cross-suite [CruxStatusBar] chrome.
///
/// One per tab, as in WaveCrux, NetCrux and SimCrux: `ProjectTabContent`
/// mounts it as the last row of the tab, inside the tab's one
/// `UncontrolledProviderScope`, so with two panes split each pane's tab shows
/// its own project file and its own violation tally. It reads every value
/// from the scope it is mounted in and never follows "the active tab" through
/// a root provider; it opens no second scope and no subscription over the
/// tab's container either, because Riverpod flushes a container from inside
/// the build of every scope or listener that mounts it, and a second mount
/// marked the tab's own widgets dirty mid-build.
///
/// The imported-report window mounts it too, over the window's own scope.
///
/// Segments: the project's file as a bare file name (the suite's file
/// segment, as WaveCrux shows its waveform file), then the severity tally of
/// the visible violations. Trailing, in the suite's order: the busy indicator
/// while engines run, the Pro extension slot, then the educational-licence
/// chip, which renders nothing at every other tier.
class LintcruxStatusBar extends ConsumerWidget {
  /// Creates the tab status bar.
  const LintcruxStatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final project = ref.watch(currentProjectProvider);
    // The file is a field of the notifier, set with the project: watching the
    // project above rebuilds this bar whenever it changes.
    final projectFile = ref
        .read(currentProjectProvider.notifier)
        .projectFilePath;
    final file = projectFile != null ? p.basename(projectFile) : project?.name;
    return _StatusBarContent(
      file: file,
      visible: ref.watch(visibleViolationsProvider),
      waived: ref.watch(waivedViolationCountProvider),
      running: ref.watch(lintRunProvider.select((s) => s.isRunning)),
      // A root-scoped list the Pro overlay overrides with const widgets; a
      // tab container is parented to the root and does not override it.
      trailing: ref.watch(statusBarTrailingWidgetsProvider),
    );
  }
}

/// The status bar under the empty canvas: says that no project is open, and
/// keeps the Pro extension slot and the educational-licence chip, so the
/// window's bottom edge keeps its shape and the edition badge stays put
/// with no tab open, as in WaveCrux.
class LintcruxIdleStatusBar extends ConsumerWidget {
  /// Creates the no-tab status bar.
  const LintcruxIdleStatusBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10N.of(context);
    return CruxStatusBar(
      semanticsLabel: l10n.accessibilityStatusBarRegion,
      segments: [CruxStatusSegment(l10n.statusBarNoProject)],
      trailing: [
        ...ref.watch(statusBarTrailingWidgetsProvider),
        const LintcruxEduStatusChip(),
      ],
    );
  }
}

/// The bar for one project: its file, the severity tally over the visible
/// violations, and a spinner while a run is in flight.
class _StatusBarContent extends StatelessWidget {
  const _StatusBarContent({
    required this.file,
    required this.visible,
    required this.waived,
    required this.running,
    required this.trailing,
  });

  /// The project's file name, or null before a project is loaded.
  final String? file;
  final List<Violation> visible;

  /// Findings the current waivers suppress. Not derived from [visible]: the
  /// table never lists suppressed rows, so counting them there always read 0.
  final int waived;
  final bool running;
  final List<Widget> trailing;

  @override
  Widget build(BuildContext context) {
    final l10n = L10N.of(context);

    // The one severity tally in the app, over the filtered/visible set. The
    // violation table used to render the identical string in its own footer
    // strip; that duplicate is gone.
    var errors = 0;
    var warnings = 0;
    var notes = 0;
    for (final v in visible) {
      switch (v.severity) {
        case Severity.fatal:
        case Severity.error:
          errors++;
        case Severity.warning:
          warnings++;
        case Severity.note:
          notes++;
        case Severity.none:
          break;
      }
    }

    final name = file;
    return CruxStatusBar(
      // The region name a screen reader announces on entering the bar, the
      // same "Status bar" every product in the suite uses.
      semanticsLabel: l10n.accessibilityStatusBarRegion,
      segments: [
        if (name != null) CruxStatusSegment(name),
        CruxStatusSegment(
          l10n.violationStatusSummary(
            visible.length,
            errors,
            warnings,
            notes,
            waived,
          ),
        ),
      ],
      // Suite grammar: progress first, then the Pro extension slot, then the
      // educational-licence statement, which renders nothing at every other
      // tier. LintCrux's bar has no panel chevron to close the slot.
      trailing: [
        if (running)
          CruxStatusBusyIndicator(semanticsLabel: l10n.statusBarBusyLintRun),
        ...trailing,
        const LintcruxEduStatusChip(),
      ],
    );
  }
}
