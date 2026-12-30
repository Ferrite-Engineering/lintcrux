// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show FutureProviderFamily;
import 'package:lintcrux/core/platform/web_mode.dart';
import 'package:lintcrux/domain/models/violation.dart';
import 'package:lintcrux/services/sarif/sarif_uri_resolver.dart';
import 'package:lintcrux/services/source_preview/source_preview_service.dart';
import 'package:lintcrux/services/source_preview/source_root_provider.dart';

/// Provider for the [SourcePreviewService] singleton. Tests override
/// with a service whose [SourcePreviewService.reader] is a fake.
final Provider<SourcePreviewService> sourcePreviewServiceProvider =
    Provider<SourcePreviewService>(
      (ref) => const SourcePreviewService(),
    );

/// Provider exposing the [SourceWindow] for [violation]. `null` when
/// [violation] is `null`; an empty window when the file cannot be read and
/// the report carried no excerpt.
///
/// Keyed by the violation rather than reading the violation-table
/// selection provider directly: selection is feature-layer UI state, so
/// the source-preview feature passes the selected violation in (e.g.
/// `sourcePreviewWindowProvider(ref.watch(selectedViolationProvider))`).
/// This keeps the services layer from importing a features/ provider.
///
/// The file is looked for at each of [SarifUriResolver.candidatePaths] in
/// turn: for a finding read from SARIF, through its `uriBaseId` and the
/// run's `originalUriBaseIds`, then beside the report, then under the folder
/// the user chose ([sourcePreviewRootProvider]). The first readable one is
/// shown. When none is (always, in the browser), the excerpt the report
/// carries is shown instead, marked [SourceWindow.fromReport].
final FutureProviderFamily<SourceWindow?, Violation?>
sourcePreviewWindowProvider = FutureProvider.family<SourceWindow?, Violation?>((
  ref,
  violation,
) async {
  if (violation == null) return null;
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
