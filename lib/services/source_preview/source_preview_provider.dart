// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show FutureProviderFamily;
import 'package:lintcrux/core/platform/web_mode.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/sarif/sarif_uri_resolver.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:lintcrux/services/source_preview/source_root_provider.dart';
import 'package:meta/meta.dart';

/// Provider for the [SourcePreviewService] singleton. Tests override
/// with a service whose [SourcePreviewService.reader] is a fake.
final Provider<SourcePreviewService> sourcePreviewServiceProvider =
    Provider<SourcePreviewService>(
      (ref) => const SourcePreviewService(),
    );

/// The key [sourcePreviewWindowProvider] is read with: a [violation] and
/// everything the window is made from that the violation's own equality
/// leaves out.
///
/// A finding's identity (`Violation ==`) is its engine, rule, file, line,
/// column and message, so a waiver or baseline matches the same finding in
/// any report. The window also depends on the `uriBaseId`, the excerpt the
/// report carries and the report's base table and directory
/// ([Violation.sourceContext]). Keyed by the violation alone, a finding
/// equal by identity to one previewed from an earlier report would be shown
/// that report's window: a family entry keeps the argument it was first
/// created with, so even a recompute would use the earlier report's data.
@immutable
class SourcePreviewRequest {
  /// Creates the request for [violation].
  const SourcePreviewRequest(this.violation);

  /// The request for [violation], or `null` when nothing is selected.
  static SourcePreviewRequest? of(Violation? violation) =>
      violation == null ? null : SourcePreviewRequest(violation);

  /// The finding to preview.
  final Violation violation;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SourcePreviewRequest) return false;
    final a = violation;
    final b = other.violation;
    return a == b &&
        a.location.uriBaseId == b.location.uriBaseId &&
        a.location.snippet == b.location.snippet &&
        a.location.contextRegion == b.location.contextRegion &&
        a.sourceContext == b.sourceContext;
  }

  @override
  int get hashCode => Object.hash(
    violation,
    violation.location.uriBaseId,
    violation.location.snippet,
    violation.location.contextRegion,
    violation.sourceContext,
  );
}

/// Counts the reports loaded into the app. Every place that commits a report
/// (the desktop import flow, the web viewer's file and URL loads) calls
/// [SourcePreviewReportGeneration.reportLoaded] once it has.
///
/// [sourcePreviewWindowProvider] watches it so a new report recomputes every
/// preview: the same report imported again after its sources came back has
/// the same findings and excerpts, and must now show the files.
final NotifierProvider<SourcePreviewReportGeneration, int>
sourcePreviewReportGenerationProvider =
    NotifierProvider<SourcePreviewReportGeneration, int>(
      SourcePreviewReportGeneration.new,
      name: 'sourcePreviewReportGeneration',
    );

/// Holds the count [sourcePreviewReportGenerationProvider] exposes.
class SourcePreviewReportGeneration extends Notifier<int> {
  @override
  int build() => 0;

  /// Records that a report was loaded, so every preview is recomputed.
  void reportLoaded() => state++;
}

/// Provider exposing the [SourceWindow] for a request's violation. `null`
/// when the request is `null`; an empty window when the file cannot be read
/// and the report carried no excerpt.
///
/// Keyed by a [SourcePreviewRequest] rather than reading the violation-table
/// selection provider directly: selection is feature-layer UI state, so
/// the source-preview feature passes the selected violation in (e.g.
/// `sourcePreviewWindowProvider(SourcePreviewRequest.of(selected))`).
/// This keeps the services layer from importing a features/ provider.
///
/// The file is looked for at each of [SarifUriResolver.candidatePaths] in
/// turn: for a finding read from SARIF, through its `uriBaseId` and the
/// run's `originalUriBaseIds`, then beside the report, then under the folder
/// the user chose ([sourcePreviewRootProvider]). The first readable one is
/// shown. When none is (always, in the browser), the excerpt the report
/// carries is shown instead, marked [SourceWindow.fromReport].
///
/// Recomputed whenever a report is loaded
/// ([sourcePreviewReportGenerationProvider]).
final FutureProviderFamily<SourceWindow?, SourcePreviewRequest?>
sourcePreviewWindowProvider =
    FutureProvider.family<SourceWindow?, SourcePreviewRequest?>((
      ref,
      request,
    ) async {
      if (request == null) return null;
      final violation = request.violation;
      ref.watch(sourcePreviewReportGenerationProvider);
      final svc = ref.watch(sourcePreviewServiceProvider);
      final sourceRoot = ref.watch(sourcePreviewRootProvider);
      final location = violation.location;
      final related = <int>{};
      for (final loc in violation.relatedLocations) {
        if (loc.file == location.file) {
          related.add(loc.line);
        }
      }
      final resolver = SarifUriResolver();
      final candidates = resolver.candidatePaths(
        file: location.file,
        uriBaseId: location.uriBaseId,
        sourceContext: violation.sourceContext,
        sourceRoot: sourceRoot,
      );
      for (final path in candidates) {
        final window = await svc.windowAround(
          file: path,
          line: location.line,
          relatedLineSet: related,
        );
        if (!window.isEmpty) return window;
      }
      final canChoose = !isWebMode && resolver.isRelative(location.file);
      final fromReport = SourceWindow.reportExcerpt(
        location: location,
        relatedLineSet: related,
        canChooseSourceRoot: canChoose,
      );
      if (fromReport != null) return fromReport;
      return SourceWindow(
        // The path as the report or engine wrote it: the one the user can
        // recognise and look for.
        file: location.file,
        startLine: 1,
        lines: const <String>[],
        highlightLine: location.line,
        canChooseSourceRoot: canChoose,
      );
    });
