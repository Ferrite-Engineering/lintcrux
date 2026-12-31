// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'dart:async';

import 'package:crux_ide_layout/crux_ide_layout.dart';
import 'package:crux_material/crux_material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:lintcrux/core/util/portable_path.dart';
import 'package:lintcrux/domain/models/lint_project.dart';
import 'package:lintcrux/features/run/providers/lint_run_notifier.dart';
import 'package:lintcrux/l10n/generated/app_localizations.dart';
import 'package:lintcrux/services/project/current_project_provider.dart';
import 'package:lintcrux/services/project/project_file_codec.dart';
import 'package:lintcrux/services/project/project_file_service.dart';
import 'package:lintcrux/services/project/project_path_resolver.dart';
import 'package:path/path.dart' as p;

/// Which of a project's file lists an entry belongs to.
enum ProjectFileKind {
  /// HDL sources (`LintProject.sourceFiles`).
  source,

  /// FPGA pin-constraint files (`LintProject.constraintFiles`).
  constraint,

  /// Liberty library files (`LintProject.libertyFiles` and every
  /// `LintProject.libertyGroups` entry).
  liberty,
}

/// Removes [absolutePath] from the open project, after confirming.
///
/// **Mirrors the add path deliberately, including the awkward part.** Adding
/// sources re-reads the AUTHORED project from disk, appends paths *relative to
/// the project directory*, writes that back, and only then resolves to
/// absolute for the running tab. Removal has to do the same in reverse or it
/// silently rewrites a portable `.lintcrux` — one whose `rootPath` and sources
/// are relative and survive being committed — into one full of this machine's
/// absolute paths. The file would still work here and break for everyone else
/// on the team, which is the worst way for it to break.
///
/// The confirmation says the file on disk is untouched, because "Remove" next
/// to a filename reads as "delete" to a reasonable person, and the cost of
/// being wrong about that is somebody's RTL.
///
/// [kind] picks which of the project's file lists the entry leaves: its
/// sources, its pin-constraint files, or its Liberty files (every group).
/// Everything else is the same path.
Future<void> removeSourceFromProject(
  BuildContext context,
  WidgetRef ref, {
  required String absolutePath,
  required String projectName,
  ProjectFileKind kind = ProjectFileKind.source,
}) async {
  final l10n = L10N.of(context);
  final project = ref.read(currentProjectProvider);
  if (project == null) return;

  final name = p.basename(absolutePath);
  final confirmed = await confirmCruxDestructiveAction(
    context,
    title: switch (kind) {
      ProjectFileKind.source => l10n.sourcesRemoveConfirmTitle,
      ProjectFileKind.constraint => l10n.constraintsRemoveConfirmTitle,
      ProjectFileKind.liberty => l10n.libertyRemoveConfirmTitle,
    },
    body: switch (kind) {
      ProjectFileKind.source => l10n.sourcesRemoveConfirmBody(name),
      ProjectFileKind.constraint => l10n.constraintsRemoveConfirmBody(name),
      ProjectFileKind.liberty => l10n.libertyRemoveConfirmBody(name),
    },
    confirmLabel: l10n.sourcesRemoveConfirmAction,
    cancelLabel: l10n.dialogCancel,
  );
  if (!confirmed || !context.mounted) return;

  // The file the tab was opened from; root + name is the fallback derivation
  // for a project loaded without one.
  final projectPath =
      ref.read(currentProjectProvider.notifier).projectFilePath ??
      p.join(project.rootPath, '${project.name}.lintcrux');
  final projectDir = p.dirname(projectPath);
  const service = ProjectFileService();

  final LintProject authored;
  try {
    authored = await service.read(projectPath);
  } on ProjectFileException catch (e) {
    if (!context.mounted) return;
    showCruxErrorSnack(context, e.message);
    return;
  }

  // Match on the RESOLVED path, not the authored string. The panel shows what
  // the running tab holds (absolute), the file stores what the author wrote
  // (usually relative), and comparing those directly removes nothing.
  bool keeps(String authoredPath) =>
      p.canonicalize(
        p.join(projectDir, projectEntryForReading(authoredPath)),
      ) !=
      p.canonicalize(absolutePath);
  List<String> kept(List<String> list) => <String>[
    for (final authoredPath in list)
      if (keeps(authoredPath)) authoredPath,
  ];
  int countOf(LintProject of) => switch (kind) {
    ProjectFileKind.source => of.sourceFiles.length,
    ProjectFileKind.constraint => of.constraintFiles.length,
    ProjectFileKind.liberty =>
      of.libertyFiles.length +
          of.libertyGroups.values.fold<int>(0, (n, l) => n + l.length),
  };
  // A Liberty file leaves libertyFiles and every group that names it; a group
  // left empty is dropped rather than kept as an empty list.
  LintProject without(LintProject from) => switch (kind) {
    ProjectFileKind.source => from.copyWith(
      sourceFiles: kept(from.sourceFiles),
    ),
    ProjectFileKind.constraint => from.copyWith(
      constraintFiles: kept(from.constraintFiles),
    ),
    ProjectFileKind.liberty => from.copyWith(
      libertyFiles: kept(from.libertyFiles),
      libertyGroups: <String, List<String>>{
        for (final entry in from.libertyGroups.entries)
          if (kept(entry.value) case final files when files.isNotEmpty)
            entry.key: files,
      },
    ),
  };
  if (countOf(without(authored)) == countOf(authored)) {
    // Nothing matched. Better to say so than to report a success that changed
    // no file and leave the user wondering why the entry is still listed.
    if (!context.mounted) return;
    showCruxErrorSnack(
      context,
      l10n.sourcesRemoveNotFound(p.basename(absolutePath)),
    );
    return;
  }

  try {
    await service.write(projectPath, without(authored));
  } on ProjectFileException catch (e) {
    if (!context.mounted) return;
    showCruxErrorSnack(context, e.message);
    return;
  }

  final resolved = resolveProjectPaths(without(authored), projectDir);
  ref
      .read(currentProjectProvider.notifier)
      .load(resolved, projectFilePath: projectPath);
  // Re-run, because the violation table still holds findings from the file
  // that was just removed. Leaving them would show violations for a source
  // the project no longer has.
  unawaited(ref.read(lintRunProvider.notifier).runAll(resolved));

  if (!context.mounted) return;
  showCruxInfoSnack(
    context,
    l10n.sourcesRemoved(p.basename(absolutePath), projectName),
  );
}
