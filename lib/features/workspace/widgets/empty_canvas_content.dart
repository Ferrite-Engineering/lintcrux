// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_material/crux_material.dart';
import 'package:crux_workspace/crux_workspace.dart' as crux;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/core/app_info/about_providers.dart';
import 'package:lintcrux/core/help_urls.dart';
import 'package:lintcrux/core/lintcrux_url_launcher.dart';
import 'package:lintcrux/features/workspace/providers/opening_project_provider.dart';
import 'package:lintcrux/features/workspace/providers/recent_lists.dart';
import 'package:lintcrux/features/workspace/widgets/empty_canvas_docs_hint.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/shared/widgets/glowing_app_icon.dart';
import 'package:path/path.dart' as p;

/// LintCrux's content composed into `crux_workspace`'s
/// [crux.EmptyCanvasState] shell when the workspace has zero tabs.
///
/// Renders the empty-canvas shell with:
/// * the LintCrux title + subtitle,
/// * a recent-projects section (the shared [crux.CruxRecentListSection] over
///   [recentProjects]),
/// * the primary actions wired through callbacks supplied by the host
///   scaffold (so the empty-canvas widget doesn't re-implement the
///   file-picker / workspace-open logic).
class EmptyCanvasContent extends ConsumerWidget {
  /// Creates an [EmptyCanvasContent].
  const EmptyCanvasContent({
    required this.onOpenProject,
    required this.onOpenSession,
    required this.onOpenWorkspace,
    required this.onNewProject,
    required this.onOpenRecentProject,
    this.onImportSarif,
    super.key,
  });

  /// Invoked when the user taps the "Open Project…" button.
  final VoidCallback onOpenProject;

  /// Invoked when the user taps the "Open Session…" button.
  final VoidCallback onOpenSession;

  /// Invoked when the user taps the "Open Workspace…" button.
  final VoidCallback onOpenWorkspace;

  /// Invoked when the user taps the "New Project…" button. Scaffolds a
  /// real, populatable `.lintcrux` project at a user-chosen save location
  /// (name from the basename, root from the parent directory) and opens
  /// it as a tab; the user adds sources / engines from project Settings.
  /// See `ViewerScaffold._handleNewProject`.
  final VoidCallback onNewProject;

  /// Invoked when the user taps a row in the recent-projects list.
  /// Receives the absolute path of the chosen project and returns whether it
  /// opened; an entry that does not open is dropped from the list. It reports
  /// its own failure.
  final Future<bool> Function(String path) onOpenRecentProject;

  /// Invoked when the user taps the "Import SARIF report…" button, or
  /// `null` to hide it. Imports a CI-generated SARIF report into a
  /// read-only viewer without re-running engines.
  final VoidCallback? onImportSarif;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = L10N.of(context);
    // The running version, shown as a muted line under the subtitle. On web
    // there is no native menu bar, so this is the only always-visible place a
    // user can read the version without knowing the palette / overflow About
    // entry points. Resolves in milliseconds; renders nothing until then.
    final version = ref.watch(aboutBuildInfoProvider).value?.version;

    final opening = ref.watch(openingProjectsProvider).firstOrNull;
    final canvas = _buildCanvas(context, l10n, version);
    if (opening == null) return canvas;
    // A project is being read: say so on the first frame after the click.
    final message = l10n.emptyCanvasOpeningProject(p.basename(opening));
    return Stack(
      fit: StackFit.expand,
      children: [
        canvas,
        Align(
          alignment: Alignment.topCenter,
          child: Material(
            elevation: 2,
            child: Semantics(
              liveRegion: true,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  const LinearProgressIndicator(),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 8,
                    ),
                    child: Text(message, textAlign: TextAlign.center),
                  ),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildCanvas(BuildContext context, L10N l10n, String? version) {
    return crux.EmptyCanvasState(
      header: const GlowingAppIcon(size: 72),
      title: l10n.emptyCanvasTitle,
      subtitle: l10n.emptyCanvasSubtitle,
      versionLabel: version == null ? null : l10n.emptyCanvasVersion(version),
      recentFilesSection: crux.CruxRecentListSection(
        list: recentProjects,
        strings: crux.CruxRecentListStrings.of(
          context,
          crux.CruxRecentKind.projects,
        ),
        icon: Icons.folder_outlined,
        onOpen: onOpenRecentProject,
        // The open reports its own failure, in its own words.
        reportFailure: false,
      ),
      primaryActions: [
        FilledButton.icon(
          onPressed: onOpenProject,
          icon: const Icon(Icons.folder_open_outlined),
          label: Text(l10n.emptyCanvasOpenProjectButton),
        ),
        OutlinedButton.icon(
          onPressed: onOpenWorkspace,
          icon: const Icon(Icons.folder_special_outlined),
          label: Text(l10n.emptyCanvasOpenWorkspaceButton),
        ),
        OutlinedButton.icon(
          onPressed: onOpenSession,
          icon: const Icon(Icons.bookmark_outline),
          label: Text(l10n.emptyCanvasOpenSessionButton),
        ),
        // Scaffolds a real, populatable `.lintcrux` project at the chosen
        // save location and opens it as a tab (see
        // `ViewerScaffold._handleNewProject`) — a genuine "New", not an
        // empty unpopulatable tab.
        OutlinedButton.icon(
          onPressed: onNewProject,
          icon: const Icon(Icons.add),
          label: Text(l10n.emptyCanvasNewProjectButton),
        ),
        // Import a CI-generated SARIF report into a read-only
        // viewer without re-running engines. Rendered only when the host
        // supplies the callback (desktop).
        if (onImportSarif != null)
          OutlinedButton.icon(
            onPressed: onImportSarif,
            icon: const Icon(Icons.file_download_outlined),
            label: Text(l10n.actionImportSarif),
          ),
      ],
      // What the other three products do for someone who is here, reading a
      // lint report. Above the suite line, which is the quieter version of
      // the same statement.
      peers: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          // Where to read more, as on WaveCrux's welcome screen: after the
          // actions, above what the other products do.
          const EmptyCanvasDocsHint(),
          const SizedBox(height: 24),
          crux.CruxSuitePeers(
            heading: l10n.emptyCanvasPeersHeading,
            entries: [
              crux.CruxSuitePeerEntry(
                product: crux.CruxSuiteProduct.waveCrux,
                blurb: l10n.emptyCanvasPeerWaveCrux,
              ),
              crux.CruxSuitePeerEntry(
                product: crux.CruxSuiteProduct.netCrux,
                blurb: l10n.emptyCanvasPeerNetCrux,
              ),
              crux.CruxSuitePeerEntry(
                product: crux.CruxSuiteProduct.simCrux,
                blurb: l10n.emptyCanvasPeerSimCrux,
              ),
            ],
            onOpenPeer: (peer) => unawaited(
              lintcruxLaunchUrl(Uri.parse(HelpUrls.suitePeer(peer.slug))),
            ),
          ),
        ],
      ),
      footer: crux.CruxSuiteFooter(
        label: l10n.emptyCanvasSuiteFooter,
        onTap: () =>
            unawaited(lintcruxLaunchUrl(Uri.parse(HelpUrls.suiteHome))),
      ),
    );
  }
}
