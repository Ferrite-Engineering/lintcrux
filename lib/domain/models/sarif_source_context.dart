// Copyright 2026 Ferrite Engineering LLC
// SPDX-License-Identifier: Apache-2.0

import 'package:meta/meta.dart';

/// One entry of a SARIF run's `originalUriBaseIds` table (SARIF 2.1.0
/// §3.14.14): the location a symbolic base id such as `%SRCROOT%` stood for
/// on the machine that wrote the report.
///
/// [uri] may itself be relative to another base, named by [uriBaseId]
/// (SARIF §3.4.4); the resolver follows the chain.
@immutable
class SarifArtifactBase {
  /// Creates a [SarifArtifactBase].
  const SarifArtifactBase({required this.uri, this.uriBaseId});

  /// The base's `uri`, as written: usually an absolute `file:` URI ending in
  /// `/`.
  final String uri;

  /// The base [uri] is relative to, or `null` when it is absolute.
  final String? uriBaseId;

  @override
  bool operator ==(Object other) =>
      other is SarifArtifactBase &&
      other.uri == uri &&
      other.uriBaseId == uriBaseId;

  @override
  int get hashCode => Object.hash(uri, uriBaseId);

  @override
  String toString() =>
      'SarifArtifactBase($uri${uriBaseId == null ? '' : ' @ $uriBaseId'})';
}

/// Where the relative paths of an imported SARIF run can be found: the run's
/// `originalUriBaseIds` table and the directory the report was read from.
///
/// An imported finding keeps its `location.file` exactly as the report wrote
/// it, so waivers, baselines and signatures match what they matched before;
/// the source preview resolves the path through this context when it opens
/// the file. One instance is shared by every finding of a run.
@immutable
class SarifSourceContext {
  /// Creates a [SarifSourceContext].
  const SarifSourceContext({
    this.originalUriBaseIds = const <String, SarifArtifactBase>{},
    this.reportDirectory,
  });

  /// The run's `originalUriBaseIds`, keyed by base id.
  final Map<String, SarifArtifactBase> originalUriBaseIds;

  /// The absolute directory of the SARIF file the run was read from, or
  /// `null` when there is none (a report fetched from a URL, or any report
  /// in the browser).
  final String? reportDirectory;

  /// A copy with [reportDirectory] replaced.
  SarifSourceContext withReportDirectory(String? reportDirectory) =>
      SarifSourceContext(
        originalUriBaseIds: originalUriBaseIds,
        reportDirectory: reportDirectory,
      );

  /// Value equality, for the source preview's cache key. Not part of a
  /// finding's identity: `Violation` equality leaves the context out.
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! SarifSourceContext) return false;
    if (other.reportDirectory != reportDirectory) return false;
    if (other.originalUriBaseIds.length != originalUriBaseIds.length) {
      return false;
    }
    for (final entry in originalUriBaseIds.entries) {
      if (other.originalUriBaseIds[entry.key] != entry.value) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
    reportDirectory,
    Object.hashAllUnordered(
      originalUriBaseIds.entries.map((e) => Object.hash(e.key, e.value)),
    ),
  );

  @override
  String toString() =>
      'SarifSourceContext(${originalUriBaseIds.keys.join(', ')}'
      '${reportDirectory == null ? '' : '; $reportDirectory'})';
}
